#!/usr/bin/env bash
# First-run test of the Company setup notebook, with no browser: the notebook runs as a one-time job with parameters.
#   1. Make source tables with the synthetic generator in <catalog>.nd_first_run_src (connector-shaped raw_* views)
#      and an empty schema <catalog>.nd_first_run.
#   2. Import the repo to a workspace folder (no bundle: the reduced install path of docs/no-cli.md).
#   3. Run 02_company_setup with: the raw_* views as tables, create_views=yes, approve=(all suggested), not_paid = the
#      four CRM-only campaigns, apply_mapping=yes, build=yes. Check the results.
#   4. Run it again with the same parameters: no new campaign_map row, no second dashboard or Genie agent.
#   5. Delete everything (also on failure): both schemas, the folder, the dashboard and the Genie agent.
# Usage (from the repo root): scripts/test_first_run.sh [warehouse id]. Exits 0 only if every check holds.
set -uo pipefail
cd "$(dirname "$0")/.."
CAT=workspace SRC=nd_first_run_src DST=nd_first_run
WH="${1:-$(jq -r '.warehouse_id // empty' .databricks/bundle/demo/variable-overrides.json 2>/dev/null)}"
WH="${WH:-$(databricks warehouses list -o json | jq -r '.[0].id')}"
WH_CHOICE="$(databricks warehouses get "$WH" -o json | jq -r '"\(.name) (\(.id))"')"
ME=$(databricks current-user me -o json | jq -r .userName)
FOLDER="/Workspace/Users/$ME/nd_scratch_first_run"
export DBSQL_WAREHOUSE="$WH" DBSQL_CATALOG="$CAT"
q() { DBSQL_SCHEMA="$1" scripts/dbsql "$2" | tail -n +2; }
fail=0
step() { if [[ $2 -eq 0 ]]; then echo "pass: $1"; else echo "FAIL: $1"; fail=1; fi; }

cleanup() {
  echo "=== cleanup ==="
  if databricks schemas get "$CAT.$DST" >/dev/null 2>&1; then
    for kind in dashboard genie; do
      for id in $(q "$DST" "select id from install_state where kind = '$kind'" 2>/dev/null); do
        if [[ $kind == dashboard ]]; then databricks lakeview trash "$id" >/dev/null 2>&1; else databricks api delete "/api/2.0/genie/spaces/$id" >/dev/null 2>&1; fi
        echo "deleted $kind $id"
      done
    done
  fi
  databricks schemas delete "$CAT.$DST" --force >/dev/null 2>&1
  databricks schemas delete "$CAT.$SRC" --force >/dev/null 2>&1
  databricks workspace delete "$FOLDER" --recursive >/dev/null 2>&1
  echo "deleted schemas $CAT.$DST, $CAT.$SRC and folder $FOLDER"
}
trap cleanup EXIT

# 0. Static checks of the notebook: at most 20 widgets, each labeled with its step number; no dbutils.notebook.run.
python3 - <<'EOF'
import re, sys
sys.path.insert(0, "src")
import nd_runner
nb = open("02_company_setup.py").read()
names = re.findall(r'dbutils\.widgets\.(?:text|dropdown|multiselect|combobox)\("(\w+)"', nb) + list(nd_runner.VIEW_TABLE_WIDGET.values())
labels = re.findall(r'dbutils\.widgets\.(?:text|dropdown|multiselect|combobox)\([^\n]*?, f?"(\d) [^"]*"\)', nb)
ok = len(set(names)) <= 20 and "dbutils.notebook.run" not in nb and len(labels) == len(re.findall(r"dbutils\.widgets\.(?:text|dropdown|multiselect|combobox)\(", nb))
print(f"notebook: {len(set(names))} widgets, {len(labels)} labeled calls, dbutils.notebook.run {'found' if 'dbutils.notebook.run' in nb else 'absent'}")
sys.exit(0 if ok else 1)
EOF
step "0 notebook: <= 20 widgets with step labels, no dbutils.notebook.run" $?

# 1. Source tables and an empty target schema.
cleanup >/dev/null 2>&1
databricks schemas create "$SRC" "$CAT" >/dev/null && databricks schemas create "$DST" "$CAT" >/dev/null
DBSQL_SCHEMA=$SRC DBSQL_DATASET=demo DBSQL_SAMPLE_DEFECTS=mapping scripts/dbsql -f src/sample/generate_synthetic.sql >/dev/null 2>&1 \
  && DBSQL_SCHEMA=$SRC scripts/dbsql -f src/sample/raw_views.sql >/dev/null 2>&1
step "1 source tables in $CAT.$SRC" $?

# 2. Import the repo (files and notebooks; gitignored files are skipped).
databricks sync --full . "$FOLDER" >/dev/null 2>&1
databricks workspace get-status "$FOLDER/02_company_setup" -o json 2>/dev/null | jq -e '.object_type == "NOTEBOOK"' >/dev/null
step "2 repo imported to $FOLDER" $?

NP=$(q "$SRC" "select concat_ws(',', collect_list(crm_campaign_id)) from input_crm_campaigns where campaign_type <> 'Paid'")
PARAMS=$(jq -n --arg c "$CAT" --arg s "$DST" --arg wh "$WH_CHOICE" --arg src "$CAT.$SRC" --arg np "$NP" '{
  catalog: $c, schema: $s, warehouse: $wh, create_schema: "no",
  spend_table: ($src + ".raw_ads_campaign_stats"), platform_table: ($src + ".raw_ads_campaign_stats"),
  booked_table: ($src + ".raw_crm_opportunity_daily"), ad_campaigns_table: ($src + ".raw_ads_campaign_stats"),
  crm_campaigns_table: ($src + ".raw_crm_campaign"), create_views: "yes", maturity_days: "auto",
  approve: "(all suggested)", not_paid: $np, apply_mapping: "yes", build: "yes"}')

run_nb() {
  local body run st t0=$SECONDS
  body=$(jq -n --arg p "$FOLDER/02_company_setup" --argjson bp "$PARAMS" '{run_name: "nd_scratch_first_run", tasks: [{task_key: "start_here", notebook_task: {notebook_path: $p, base_parameters: $bp}}]}')
  run=$(databricks jobs submit --json "$body" --no-wait -o json | jq -r .run_id)
  while :; do
    st=$(databricks jobs get-run "$run" -o json 2>/dev/null | jq -r '.state.life_cycle_state // empty')
    [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
    sleep 5
  done
  RUN_SECONDS=$((SECONDS - t0))
  local task; task=$(databricks jobs get-run "$run" -o json | jq -r '.tasks[0].run_id')
  OUT=$(databricks jobs get-run-output "$task" -o json)
  RESULT=$(jq -r '.metadata.state.result_state' <<<"$OUT")
  EXIT=$(jq -r '.notebook_output.result // empty' <<<"$OUT")
  echo "run $run: $RESULT in ${RUN_SECONDS}s; exit value: ${EXIT:0:600}"
  [[ "$RESULT" == SUCCESS ]] || jq -r '.error, .error_trace' <<<"$OUT" | head -30
}

# 3. First run.
run_nb
[[ "$RESULT" == SUCCESS ]]; step "3a notebook run succeeds" $?
[[ $RUN_SECONDS -le 360 ]]; step "3b run takes <= 6 minutes (${RUN_SECONDS}s)" $?
n=$(q "$DST" "select count(*) from information_schema.tables where table_schema = '$DST' and table_type = 'VIEW' and table_name in ('input_spend', 'input_platform_conversions', 'input_booked_conversions', 'input_source_campaigns', 'input_crm_campaigns')")
[[ "$n" == 5 ]]; step "3c the five views exist ($n)" $?
d=$(q "$DST" "select concat_ws(' ',
  abs((select sum(spend) from input_spend) - (select sum(spend) from $CAT.$SRC.input_spend)) < 1e-3,
  abs((select sum(conversions) from input_platform_conversions) - (select sum(conversions) from $CAT.$SRC.input_platform_conversions)) < 1e-6,
  abs((select sum(conversions) from input_booked_conversions) - (select sum(conversions) from $CAT.$SRC.input_booked_conversions)) < 1e-6,
  abs((select sum(value) from input_booked_conversions) - (select sum(value) from $CAT.$SRC.input_booked_conversions)) < 1e-3,
  (select count(*) from input_crm_campaigns) = (select count(*) from $CAT.$SRC.input_crm_campaigns),
  (select count(*) from input_source_campaigns) = (select count(distinct campaign_id) from $CAT.$SRC.input_spend))")
[[ "$d" == "true true true true true true" ]]; step "3d view totals equal the generator's input tables ($d)" $?
r=$(q "$DST" "select count(*) from readiness_report")
[[ "$r" == 12 ]]; step "3e readiness_report has 12 rows" $?
rb=$(jq -r '.rate_before // empty' <<<"$EXIT"); ra=$(jq -r '.rate_after // empty' <<<"$EXIT")
python3 -c "import sys; sys.exit(0 if float('$ra' or 0) > float('$rb' or 1) else 1)"; step "3f match rate rises after approval ($rb -> $ra)" $?
m=$(q "$DST" "select concat(count(*), ' ', count_if(approved_by = '$ME'), ' ', count_if(approved_by like 'auto:%')) from campaign_map")
read -r m_n m_me m_auto <<<"$m"
[[ "$m_n" -gt 0 && "$m_n" == "$m_me" && "$m_auto" == 0 ]]; step "3g campaign_map: $m_n rows, all approved by $ME, none auto:" $?
b=$(q "$DST" "select count(*) from brief_next_10pct")
[[ "${b:-0}" -gt 0 ]]; step "3h build tables exist; brief_next_10pct has $b rows" $?
s=$(q "$DST" "select concat(count_if(kind = 'dashboard'), ' ', count_if(kind = 'genie')) from install_state")
[[ "$s" == "1 1" ]]; step "3i install_state has one dashboard row and one Genie row ($s)" $?
DID=$(q "$DST" "select id from install_state where kind = 'dashboard'"); SID=$(q "$DST" "select id from install_state where kind = 'genie'")
databricks lakeview get "$DID" >/dev/null 2>&1 && databricks api get "/api/2.0/genie/spaces/$SID" >/dev/null 2>&1
step "3j the dashboard and the Genie agent exist" $?
t=$(databricks api get "/api/2.0/genie/spaces/$SID?include_serialized_space=true" | jq -r '.serialized_space | fromjson | [.data_sources.tables[].identifier | startswith("'"$CAT.$DST."'")] | all')
[[ "$t" == true ]]; step "3k the Genie agent reads $CAT.$DST" $?

# 4. Second run with the same parameters.
run_nb
m2=$(q "$DST" "select count(*) from campaign_map"); s2=$(q "$DST" "select concat(count_if(kind = 'dashboard'), ' ', count_if(kind = 'genie')) from install_state")
[[ "$RESULT" == SUCCESS && "$m2" == "$m_n" && "$s2" == "1 1" ]]; step "4 second run: no new campaign_map row ($m_n -> $m2), objects updated not duplicated ($s2)" $?

[[ $fail -eq 0 ]] && echo "test_first_run: all checks pass" || echo "test_first_run: FAILED"
exit $fail
