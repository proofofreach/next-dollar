#!/usr/bin/env bash
# AI isolation proof: plans are identical with AI on and off.
#   1. build with enable_ai=false, copy the five plan objects; 2. run the AI helpers (setup job, AI on);
#   3. build again with enable_ai=true;                         4. compare each object with its copy, row by row on its
#      natural key: numbers within 1e-9 relative, other columns exactly (iso_check_sql, src/tests/00_snapshot.sql).
# The copies (iso_off_*) are dropped at exit, also on failure.
# Usage (from the repo root, after scripts/install.sh <target>): scripts/test_ai_isolation.sh [target, default demo]
# Exits 1 on any difference. Run it while no other install runs.
set -uo pipefail
cd "$(dirname "$0")/.."
T="${1:-demo}"
SCHEMA=$(databricks bundle validate -t "$T" -o json 2>/dev/null | jq -r '.variables.schema.value')
q() { DBSQL_SCHEMA="$SCHEMA" scripts/dbsql "$1"; }

# Run a job of this target with optional job parameters and wait for it. The CLI's own wait can lose its connection
# on long runs, so this polls.
run_job() {
  local key=$1 params=${2:-"{}"} job run st
  job=$(databricks bundle summary -t "$T" -o json | jq -r ".resources.jobs.$key.id")
  run=$(databricks jobs run-now --json "{\"job_id\": $job, \"job_parameters\": $params}" --no-wait -o json | jq -r .run_id)
  while :; do
    st=$(databricks jobs get-run "$run" -o json 2>/dev/null | jq -r '.state.life_cycle_state // empty')
    [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
    sleep 10
  done
  databricks jobs get-run "$run" -o json | jq -r '.state.result_state'
}

echo "=== 1. build with enable_ai=false ($T) ==="
r=$(run_job next_dollar_build '{"enable_ai": "false"}'); echo "build: $r"; [[ $r == SUCCESS ]] || exit 1
OBJECTS="campaign_daily campaign_economics rebalance_plan scenario_summary brief_next_10pct"
cleanup() { for o in $OBJECTS; do q "drop table if exists iso_off_$o" >/dev/null 2>&1; done; }
trap cleanup EXIT
for o in $OBJECTS; do q "create or replace table iso_off_$o as select * from $o" >/dev/null; done
# The build snapshots and the helper function iso_check_sql (src/tests/00_snapshot.sql); the install does not make them.
DBSQL_SCHEMA="$SCHEMA" DBSQL_DATASET="$(databricks bundle validate -t "$T" -o json 2>/dev/null | jq -r '.variables.dataset.value')" DBSQL_ENABLE_AI=false scripts/dbsql -f src/tests/00_snapshot.sql >/dev/null 2>&1 || { echo "snapshot failed"; exit 1; }
echo "=== 2. AI helpers (next_dollar_setup, enable_ai=true) ==="
t2=$(q "select cast(current_timestamp() as string)" | tail -1)
r=$(run_job next_dollar_setup '{"enable_ai": "true"}'); echo "setup: $r"; [[ $r == SUCCESS ]] || exit 1
q "select stage, status, coalesce(reason, '') reason, rows_written from ai_run_log where run_at >= timestamp'$t2' order by run_at"
# The proof is empty if every AI stage was skipped: at least one must have run and written rows.
n_ok=$(q "select count(*) from ai_run_log where run_at >= timestamp'$t2' and status = 'ok' and rows_written > 0" | tail -1)
[[ "$n_ok" -ge 1 ]] || { echo "test_ai_isolation ($T): FAILED: no AI stage ran, so nothing was tested"; exit 1; }
echo "=== 3. build with enable_ai=true ==="
r=$(run_job next_dollar_build '{"enable_ai": "true"}'); echo "build: $r"; [[ $r == SUCCESS ]] || exit 1
echo "=== 4. compare ==="
fail=0
for o in $OBJECTS; do
  keys=$(q "select key_columns from build_fingerprint where object = '$o'" | tail -1)
  sql=$(q "select iso_check_sql('AI on/off', '$o', 'iso_off_$o', '$keys')" | tail -1)
  if res=$(q "$sql" 2>&1); then echo "$(tail -1 <<<"$res")"; else echo "$res"; fail=1; fi
done
if [[ $fail -ne 0 ]]; then echo "test_ai_isolation ($T): FAILED"; exit 1; fi
echo "test_ai_isolation ($T): pass, 5 of 5 objects equal with AI off and on (numbers within 1e-9 relative)"
