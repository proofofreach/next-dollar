#!/usr/bin/env bash
# Value-loop integration test of the shipped SQL (docs/value-loop.md). Synthetic data only.
#   1. Deploy the loop target (schema next_dollar_loop) and build it with the demo sample (180 days).
#   2. Accept a rebalance with a holdout (src/loop/15_accept.sql) and execute it: sample_plan_execution gets each
#      move_now campaign's scale from the plan's effective_from.
#   3. Build with sample_defects=loop (253 days; leads follow the planted curve at the new spend). Check: status read or
#      not_enough_power; compliance 0.9 to 1.1; |b - b*| <= 3 se, where b* is the reader's formula with dy replaced by
#      sample_ground_truth.true_b x ds. The early read has a status. Copy the read to the demo schema as sim_tie_readout
#      (the simulation ties its reader to it).
#   4. Build with sample_defects=loop_flat (no response). Check: |b| <= 3 se; verdict below_range when the status is read.
#   5. Destroy the target (also on failure).
# Usage (from the repo root): scripts/test_loop.sh. Exits 0 only if every check holds. About 8 minutes.
set -uo pipefail
cd "$(dirname "$0")/.."
T=loop SCHEMA=next_dollar_loop
WH="$(jq -r '.warehouse_id // empty' .databricks/bundle/demo/variable-overrides.json 2>/dev/null)"
export DBSQL_WAREHOUSE="${WH:-$(databricks warehouses list -o json | jq -r '.[0].id')}"
q() { DBSQL_SCHEMA=$SCHEMA scripts/dbsql "$1" | tail -n +2; }
fail=0
step() { if [[ $2 -eq 0 ]]; then echo "pass: $1"; else echo "FAIL: $1"; fail=1; fi; }
trap 'databricks bundle destroy -t $T --auto-approve >/dev/null 2>&1; echo "destroyed target $T"' EXIT

run_build() {
  local job run st
  job=$(databricks bundle summary -t $T -o json | jq -r '.resources.jobs.next_dollar_build.id')
  run=$(databricks jobs run-now --json "{\"job_id\": $job, \"job_parameters\": {\"sample_defects\": \"$1\"}}" --no-wait -o json | jq -r .run_id)
  while :; do
    st=$(databricks jobs get-run "$run" -o json 2>/dev/null | jq -r '.state.life_cycle_state // empty')
    [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
    sleep 3
  done
  databricks jobs get-run "$run" -o json | jq -r '.state.result_state'
}

# 1. Deploy and build.
scripts/generate.sh $T >/dev/null
databricks bundle deploy -t $T >/dev/null 2>deploy_loop.err || grep -q genie_spaces deploy_loop.err; step "1a deploy -t $T" $?
rm -f deploy_loop.err
r=$(run_build mapping); [[ $r == SUCCESS ]]; step "1b build (mapping): $r" $?

# 2. Accept a rebalance with a holdout, and execute it.
PLAN=$(uuidgen | tr 'A-Z' 'a-z')
DBSQL_SCHEMA=$SCHEMA DBSQL_PLAN_ID=$PLAN DBSQL_PLAN_EXTRA_PCT=0 DBSQL_PLAN_HOLDOUT=0.5 DBSQL_DECIDED_BY="test_loop.sh" \
  bash -c 'scripts/dbsql -f src/loop/14_stage.sql >/dev/null && scripts/dbsql -f src/loop/15_accept.sql' 2>/dev/null | tail -1
q "insert into sample_plan_execution select l.campaign_id, p.effective_from, l.target_scale
   from plan_ledger_lines l join plan_ledger p using (plan_id) where p.plan_id = '$PLAN' and l.arm = 'move_now'" >/dev/null
dmax=$(q "select max(abs(nm - nh)) from (select direction, count_if(arm = 'move_now') nm, count_if(arm = 'hold') nh
          from plan_ledger_lines where plan_id = '$PLAN' and direction <> 'none' group by direction)")
n=$(q "select count(*) from sample_plan_execution")
[[ "$n" -gt 0 && "${dmax:-9}" -le 1 ]]; step "2 plan accepted and executed: $n campaigns move now; halves differ by at most one per direction" $?
rb=$(q "select max(abs(l.planned_spend_after - p.spend_after)) from plan_ledger_lines l join plan_budget(0, 0.5, 1.5, 0.5) p using (campaign_id) where l.plan_id = '$PLAN'")
python3 -c "import sys; sys.exit(0 if float('${rb:-9}') <= 0.01 else 1)"; step "2b the plan can be rebuilt from its arguments (max gap $rb)" $?

# 3. Build with the planted response.
r=$(run_build loop); [[ $r == SUCCESS ]]; step "3a build (loop, 253 days): $r" $?
q "select read_type, status, round(compliance, 3), round(b, 3), round(se, 3), coalesce(verdict, '-'), n_rows, n_move_now, n_hold from plan_readout order by read_type"
BSTAR="select b from readout_estimate((select collect_list(named_struct('plan_id', l.plan_id, 'read_type', l.read_type, 'direction', l.grp,
  'arm', l.arm, 'valid', l.valid, 'n0', l.n0, 'n1', l.n1, 'ds', l.ds, 'dy', g.true_b * l.ds, 'z', l.z, 'base', l.base,
  'value_per_conversion', l.value_per_conversion, 'waiting', l.waiting)) from plan_readout_lines l join sample_ground_truth g using (campaign_id)
  where l.read_type = 'booked')) where read_type = 'booked'"
chk=$(q "with s as ($BSTAR) select concat_ws(' ', status in ('read', 'not_enough_power'), compliance between 0.9 and 1.1,
         abs(b - (select b from s)) <= 3 * se, round(b, 4), round((select b from s), 4), round(se, 4))
       from plan_readout where read_type = 'booked'")
echo "loop: $chk (status ok, compliance ok, |b - b*| <= 3 se, b, b*, se)"
[[ "$chk" == "true true true "* ]]; step "3b loop: status, compliance and b near b*" $?
e=$(q "select status from plan_readout where read_type = 'early_platform'")
[[ -n "$e" ]]; step "3c loop: the early read has a status ($e)" $?
DBSQL_SCHEMA=next_dollar_demo scripts/dbsql "create or replace table sim_tie_readout
  comment 'Synthetic data only: the booked read of scripts/test_loop.sh (rows and plan_readout b and se). The simulation ties its reader to it.'
  as select l.direction, l.arm, l.valid, l.n0, l.n1, l.ds, l.dy, l.z, r.b as plan_b, r.se as plan_se
  from workspace.$SCHEMA.plan_readout_lines l join workspace.$SCHEMA.plan_readout r using (plan_id, read_type)
  where l.read_type = 'booked'" >/dev/null
step "3d tie-in data copied to next_dollar_demo.sim_tie_readout" $?

# 4. Build with no response.
r=$(run_build loop_flat); [[ $r == SUCCESS ]]; step "4a build (loop_flat): $r" $?
q "select read_type, status, round(compliance, 3), round(b, 3), round(se, 3), coalesce(verdict, '-') from plan_readout order by read_type"
chk=$(q "select concat_ws(' ', abs(b) <= 3 * se, status <> 'read' or verdict = 'below_range') from plan_readout where read_type = 'booked'")
[[ "$chk" == "true true" ]]; step "4b loop_flat: |b| <= 3 se; below_range when read ($chk)" $?
e=$(q "select status from plan_readout where read_type = 'early_platform'")
[[ -n "$e" ]]; step "4c loop_flat: the early read has a status ($e)" $?

[[ $fail -eq 0 ]] && echo "test_loop: all checks pass" || echo "test_loop: FAILED"
exit $fail
