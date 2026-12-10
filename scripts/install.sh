#!/usr/bin/env bash
# One-command install: deploy the bundle, build the tables, then deploy again so the Genie agent
# (which needs its tables to exist) is created.
# Usage: scripts/install.sh [target] [extra bundle flags, e.g. --var catalog=main]
# Targets: demo (synthetic sample, default), criteo (case study), custom (your own input_* tables),
#          messy (gate test: the synthetic sample with planted defects; the build is expected to fail at readiness_gate).
# The build runs the readiness gate (a Lakeflow pipeline) before the model. Run one install at a time: Free Edition
# runs one pipeline of each type at a time.
# The full test suite is a separate job: databricks bundle run next_dollar_verify -t <target>
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-demo}"; shift || true
SECONDS=0
[[ "$TARGET" == messy ]] && echo "Target messy: the build is expected to fail at readiness_gate."

# Schema of the target, for the readiness report query.
schema_of() {
  databricks bundle validate -t "$TARGET" "$@" -o json 2>/dev/null | jq -r '.variables.schema.value // empty'
}

echo "=== deploy ($TARGET) ==="
# The first deploy on a fresh schema fails only on the Genie agent, because its tables don't exist yet.
if ! databricks bundle deploy -t "$TARGET" "$@" 2>deploy.err; then
  if grep -q "genie_spaces" deploy.err && ! grep -E "Error" deploy.err | grep -vq "genie_spaces"; then
    echo "Genie agent waits for tables; continuing."
  else
    cat deploy.err >&2; rm -f deploy.err; exit 1
  fi
fi
rm -f deploy.err
SCHEMA="$(schema_of "$@")"

report() {
  # $1 = SQL filter. Prints nothing if readiness_report does not exist yet.
  DBSQL_SCHEMA="$SCHEMA" scripts/dbsql "select check_id, status, value, threshold, detail from readiness_report $1 order by severity, check_id" 2>/dev/null || true
}

echo "=== build ($TARGET) at ${SECONDS}s: load inputs, campaign map, readiness gate, model, planner, stored scenarios, smoke test ==="
# Start the run and poll it. Polling retries through short network errors, which a single long-lived CLI wait does not.
JOB=$(databricks bundle summary -t "$TARGET" "$@" -o json | jq -r '.resources.jobs.next_dollar_build.id')
RUN=$(databricks jobs run-now --json "{\"job_id\": $JOB}" --no-wait -o json | jq -r .run_id)
echo "Run: $RUN"
while :; do
  RJ=$(databricks jobs get-run "$RUN" -o json 2>/dev/null) || { sleep 10; continue; }
  st=$(jq -r '.state.life_cycle_state // empty' <<<"$RJ")
  [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
  sleep 10
done
jq -r '.run_page_url // empty' <<<"$RJ"
jq -r '.tasks | sort_by(.start_time)[] | "  \(.task_key): \(.state.result_state // .state.life_cycle_state) (\((.execution_duration // 0) / 1000 | floor) s)"' <<<"$RJ" > build.log
if [[ "$(jq -r '.state.result_state' <<<"$RJ")" != SUCCESS ]]; then
  cat build.log >&2
  echo "Build failed. Failed tasks: $(jq -r '[.tasks[] | select(.state.result_state == "FAILED") | .task_key] | join(", ")' <<<"$RJ")" >&2
  echo "=== input checks that did not pass (readiness_report in $SCHEMA) ===" >&2
  report "where status <> 'pass'" >&2
  exit 1
fi
cat build.log
echo "=== input checks: $(DBSQL_SCHEMA="$SCHEMA" scripts/dbsql "select concat_ws(', ', collect_list(concat(n, ' ', status))) from (select status, count(*) n from readiness_report group by all order by status)" 2>/dev/null | tail -1) ==="

echo "=== deploy again at ${SECONDS}s: Genie agent ==="
databricks bundle deploy -t "$TARGET" "$@"

echo "=== done in ${SECONDS}s. Full test suite (optional): databricks bundle run next_dollar_verify -t $TARGET ==="
databricks bundle summary -t "$TARGET" "$@"
