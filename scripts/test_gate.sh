#!/usr/bin/env bash
# Gate test: deploy the messy target (the synthetic sample with every planted defect), run its build, and check that
# the readiness gate stops it and names each defect. Then destroy the target. Exits 0 only if every step holds.
# Usage (from the repo root): scripts/test_gate.sh
# Takes about 3 minutes.
set -uo pipefail
cd "$(dirname "$0")/.."
T=messy
SCHEMA=next_dollar_messy
fail=0
step() { if [[ $2 -eq 0 ]]; then echo "pass: step $1"; else echo "FAIL: step $1"; fail=1; fi; }

# 1. Generate the Genie and dashboard definitions, and deploy. The first deploy fails only on the Genie agent, whose
#    tables do not exist yet.
scripts/generate.sh "$T" >/dev/null
if databricks bundle deploy -t "$T" 2>deploy_messy.err || grep -q "genie_spaces" deploy_messy.err; then
  step "1 deploy -t $T" 0
else
  cat deploy_messy.err >&2; step "1 deploy -t $T" 1
fi
rm -f deploy_messy.err

# 2. The build must fail, and the failed task must be readiness_gate.
JOB=$(databricks bundle summary -t "$T" -o json | jq -r '.resources.jobs.next_dollar_build.id')
RUN=$(databricks jobs run-now --json "{\"job_id\": $JOB}" --no-wait -o json | jq -r .run_id)
while :; do
  st=$(databricks jobs get-run "$RUN" -o json 2>/dev/null | jq -r '.state.life_cycle_state // empty')
  [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
  sleep 3
done
RJ=$(databricks jobs get-run "$RUN" -o json)
result=$(jq -r '.state.result_state' <<<"$RJ")
failed=$(jq -r '[.tasks[] | select(.state.result_state == "FAILED") | .task_key] | join(",")' <<<"$RJ")
echo "build result: $result; failed tasks: ${failed:-none}"
[[ "$result" != SUCCESS && "$failed" == readiness_gate ]]; step "2 build fails at readiness_gate" $?

# 2b. The gate's error text names each failed hard check.
TRUN=$(jq -r '.tasks[] | select(.task_key == "readiness_gate") | .run_id' <<<"$RJ")
MSG="$(jq -r '.tasks[] | select(.task_key == "readiness_gate") | .state.state_message // empty' <<<"$RJ") $(databricks jobs get-run-output "$TRUN" -o json 2>/dev/null | jq -r '.error // empty')"
echo "gate message: ${MSG:0:400}"
miss=""; for c in booked_match_rate date_coverage no_negative_values no_null_keys; do grep -q "$c" <<<"$MSG" || miss+=" $c"; done
[[ -z "$miss" ]]; step "2b gate error names the failed checks${miss:+ (missing:$miss)}" $?

# 3. readiness_report shows the planted defects (docs/readiness.md, D1-D7).
REPORT=$(DBSQL_SCHEMA=$SCHEMA scripts/dbsql "select check_id, status, value from readiness_report order by check_id")
echo "$REPORT"
want="auto_approved_mappings pass
booked_match_rate fail
crm_tieout pass
date_coverage fail
immature_cohorts warn
inputs_not_empty pass
no_negative_values fail
no_null_keys fail
paused_campaigns warn
spend_without_bookings warn
time_window pass
unmatched_queue warn"
got=$(tail -n +2 <<<"$REPORT" | awk -F'\t' '{print $1, $2}')
vals=$(tail -n +2 <<<"$REPORT" | awk -F'\t' '$1=="no_negative_values"||$1=="no_null_keys"||$1=="paused_campaigns"{printf "%s=%s ", $1, $3+0}')
echo "values: $vals"
[[ "$got" == "$want" && "$vals" == "no_negative_values=3 no_null_keys=5 paused_campaigns=3 " ]]; step "3 readiness_report names each defect" $?

# 4. The model was not built.
n=$(DBSQL_SCHEMA=$SCHEMA scripts/dbsql "select count(*) from information_schema.tables where table_schema = '$SCHEMA' and table_name = 'campaign_daily'" | tail -1)
[[ "$n" == 0 ]]; step "4 campaign_daily does not exist" $?

# 5. Destroy the target.
databricks bundle destroy -t "$T" --auto-approve >/dev/null 2>&1; step "5 destroy -t $T" $?

[[ $fail -eq 0 ]] && echo "test_gate: all steps pass" || echo "test_gate: FAILED"
exit $fail
