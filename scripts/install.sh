#!/usr/bin/env bash
# One-command install: check the tools, resolve the three values (catalog, schema, warehouse), generate the Genie and
# dashboard definitions, deploy the bundle, run the build job, and print what to do next.
# Usage: scripts/install.sh [target] [--catalog C] [--schema S] [--warehouse ID] [--instance NAME] [extra bundle flags]
# Targets: demo (synthetic sample, default), criteo (case study), custom (your own input_* tables or views),
#          messy (gate test: the synthetic sample with planted defects; the build is expected to fail at readiness_gate).
# The three values are saved in .databricks/bundle/<target>/variable-overrides.json. Later `databricks bundle run`,
# `summary` and `destroy` read them, so they need no --var. See docs/configuration.md.
# The full test suite is a separate job: databricks bundle run next_dollar_verify -t <target>
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET=demo
[[ $# -gt 0 && "$1" != -* ]] && { TARGET="$1"; shift; }
CATALOG="" SCHEMA="" WAREHOUSE="" INSTANCE="" EXTRA=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --instance) INSTANCE="${2:?supply a short instance name}"; shift 2 ;;
    --catalog) CATALOG="$2"; shift 2 ;;
    --schema) SCHEMA="$2"; shift 2 ;;
    --warehouse) WAREHOUSE="$2"; shift 2 ;;
    *) EXTRA+=("$1"); shift ;;
  esac
done
SECONDS=0
die() { echo "install: $*" >&2; exit 1; }

# --- Preflight: one line each on failure, with the fix. ---------------------------------------------------------
command -v jq >/dev/null || die "jq not found. Install it (macOS: brew install jq)."
command -v python3 >/dev/null || die "python3 not found. Install Python 3."
command -v databricks >/dev/null || die "databricks CLI not found. Install v1.30 or later: https://docs.databricks.com/dev-tools/cli/install"
v=$(databricks --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
[[ "$(printf '%s\n' 1.30.0 "$v" | sort -V | head -1)" == 1.30.0 ]] || die "databricks CLI $v is too old. Upgrade to v1.30 or later."
ME=$(databricks current-user me -o json 2>/dev/null) \
  || die "databricks current-user me failed. Run: databricks auth login, or set DATABRICKS_CONFIG_PROFILE to the right profile."
USER_NAME=$(jq -r .userName <<<"$ME")
# The host, from the environment or the profile in ~/.databrickscfg (no extra CLI call).
HOST="${DATABRICKS_HOST:-$(awk -v p="[${DATABRICKS_CONFIG_PROFILE:-DEFAULT}]" '$0 == p {f=1; next} /^\[/ {f=0} f && $1 == "host" {print $3; exit}' ~/.databrickscfg 2>/dev/null || true)}"
echo "Workspace ${HOST:-?} as $USER_NAME (profile ${DATABRICKS_CONFIG_PROFILE:-DEFAULT}), target $TARGET"
[[ "$TARGET" == messy ]] && echo "Target messy: the build is expected to fail at readiness_gate."

# --- The three values: flag, else saved, else detected. ---------------------------------------------------------
OVR=".databricks/bundle/$TARGET/variable-overrides.json"
mkdir -p "$(dirname "$OVR")"; [[ -f "$OVR" ]] || echo '{}' > "$OVR"
saved() { jq -r --arg k "$1" '.[$k] // empty' "$OVR"; }
# Use one instance per checkout so generated links and bundle overrides
# never change another instance. Keep the default deployment unchanged.
SUFFIX=$(saved deployment_suffix)
if [[ -n "$INSTANCE" ]]; then
  [[ "$INSTANCE" =~ ^[a-z][a-z0-9_]{0,23}$ ]] || die "instance must be a short lowercase identifier"
  [[ -z "$(saved schema)" || "$SUFFIX" == "--$INSTANCE" ]] || die "use a fresh checkout for a different instance"
  SUFFIX="--$INSTANCE"
fi
NEW_SCHEMA=0
if [[ -z "$CATALOG" ]]; then CATALOG=$(saved catalog); fi
if [[ -z "$CATALOG" ]]; then
  for c in workspace main; do databricks catalogs get "$c" >/dev/null 2>&1 && { CATALOG=$c; break; }; done
  [[ -n "$CATALOG" ]] || die "no catalog named workspace or main. Run again with --catalog <name>."
fi
if [[ -z "$SCHEMA" ]]; then SCHEMA=$(saved schema); fi
if [[ -z "$SCHEMA" ]]; then
  SCHEMA=$(scripts/generate.sh "$TARGET" >/dev/null && jq -r '.data_sources.metric_views[0].identifier' "resources/generated/$TARGET.geniespace.json" | cut -d. -f2)
fi
if [[ -n "$SUFFIX" ]]; then
  ending="_${SUFFIX#--}"
  [[ "$SCHEMA" == *"$ending" ]] || SCHEMA="$SCHEMA$ending"
  jq --arg suffix "$SUFFIX" --arg target "$TARGET" --arg source "$CATALOG.$SCHEMA" '
    .deployment_suffix = $suffix |
    if $target == "demo" then .setup_source_schema = $source else . end' "$OVR" > "$OVR.tmp" && mv "$OVR.tmp" "$OVR"
fi
[[ "$SCHEMA" != "$(saved schema)" || "$CATALOG" != "$(saved catalog)" ]] && NEW_SCHEMA=1
if [[ -z "$WAREHOUSE" ]]; then WAREHOUSE=$(saved warehouse_id); fi
if [[ -z "$WAREHOUSE" ]]; then
  WL=$(databricks warehouses list -o json)
  NAME=$(grep -A2 'lookup:' databricks.yml | grep -m1 'warehouse:' | sed 's/.*warehouse:[[:space:]]*//')
  WAREHOUSE=$(jq -r --arg n "$NAME" '[.[] | select(.name == $n)][0].id // empty' <<<"$WL")
  if [[ -z "$WAREHOUSE" ]]; then
    WAREHOUSE=$(jq -r '[.[] | select(.enable_serverless_compute == true)][0].id // .[0].id // empty' <<<"$WL")
    [[ -n "$WAREHOUSE" ]] || die "no SQL warehouse found. Create one, or run again with --warehouse <id>."
    echo "No warehouse named '$NAME'. Using $(jq -r --arg i "$WAREHOUSE" '.[] | select(.id == $i) | .name' <<<"$WL") ($WAREHOUSE)."
  fi
fi
jq --arg c "$CATALOG" --arg s "$SCHEMA" --arg w "$WAREHOUSE" '. + {catalog: $c, schema: $s, warehouse_id: $w}' "$OVR" > "$OVR.tmp" && mv "$OVR.tmp" "$OVR"
echo "Catalog $CATALOG, schema $SCHEMA, warehouse $WAREHOUSE (saved in $OVR)"
# custom and criteo schemas are not bundle-managed: create the schema if it does not exist.
if [[ $NEW_SCHEMA == 1 && ( "$TARGET" == custom || "$TARGET" == criteo ) ]]; then
  databricks schemas get "$CATALOG.$SCHEMA" >/dev/null 2>&1 || { databricks schemas create "$SCHEMA" "$CATALOG" >/dev/null && echo "Created schema $CATALOG.$SCHEMA."; }
fi
export DBSQL_WAREHOUSE="$WAREHOUSE" DBSQL_CATALOG="$CATALOG" DBSQL_SCHEMA="$SCHEMA"
# The CLI resolves the warehouse `lookup` in databricks.yml before it reads the overrides file, and fails when no
# warehouse has that name. An environment variable wins over the lookup, so the detected warehouse is used.
export BUNDLE_VAR_warehouse_id="$WAREHOUSE"

# --- Deploy. ----------------------------------------------------------------------------------------------------
scripts/generate.sh "$TARGET" >/dev/null
echo "=== deploy ($TARGET) at ${SECONDS}s ==="
GENIE_LATER=0
if ! databricks bundle deploy -t "$TARGET" "${EXTRA[@]+"${EXTRA[@]}"}" 2>deploy.err; then
  # On a new schema only the Genie agent fails, because its tables do not exist yet.
  if grep -q "genie_spaces" deploy.err && ! grep -E "Error" deploy.err | grep -vq "genie_spaces"; then
    GENIE_LATER=1; echo "The Genie agent is created after the first build."
  else
    cat deploy.err >&2; rm -f deploy.err; exit 1
  fi
fi
rm -f deploy.err
SUM=$(databricks bundle summary -t "$TARGET" "${EXTRA[@]+"${EXTRA[@]}"}" -o json)

# An empty custom schema needs the notebook before the first build. Keep CLI errors distinct
# from an absent input, and never claim a successful build on this path.
ROOT=$(jq -er '.workspace.file_path' <<<"$SUM" | sed 's#^/Workspace##')
BASE=$(jq -er '.resources.jobs.next_dollar_build.url' <<<"$SUM" | sed -E 's#(https://[^/]+)/.*#\1#')
if [[ "$TARGET" == custom ]]; then
  missing=()
  for input in input_spend input_platform_conversions input_booked_conversions; do
    state=$(databricks tables exists "$CATALOG.$SCHEMA.$input" -o json) || die "cannot inspect $input. Check catalog and schema access."
    case "$(jq -r '.table_exists' <<<"$state")" in
      true) ;;
      false) missing+=("$input") ;;
      *) die "could not determine whether $input exists." ;;
    esac
  done
  if (( ${#missing[@]} )); then
    echo "Setup required. No build started. Missing or inaccessible in $CATALOG.$SCHEMA: ${missing[*]}"
    echo "Company setup: $BASE/#workspace$ROOT/02_company_setup"
    echo "Connect your tables in step 2. Check readiness and approve links in steps 3 and 4."
    echo "Run scripts/install.sh custom again to build and finish the dashboard and Genie setup."
    exit 2
  fi
fi

# --- Build. -----------------------------------------------------------------------------------------------------
echo "=== build ($TARGET) at ${SECONDS}s: load inputs, campaign map, readiness gate, model, planner, brief, smoke test ==="
JOB=$(jq -r '.resources.jobs.next_dollar_build.id' <<<"$SUM")
RUN=$(databricks jobs run-now --json "{\"job_id\": $JOB}" --no-wait -o json | jq -r .run_id)
echo "Run: $RUN"
# Poll. Polling retries through short network errors, which a single long-lived CLI wait does not.
while :; do
  RJ=$(databricks jobs get-run "$RUN" -o json 2>/dev/null) || { sleep 3; continue; }
  st=$(jq -r '.state.life_cycle_state // empty' <<<"$RJ")
  [[ "$st" == TERMINATED || "$st" == INTERNAL_ERROR || "$st" == SKIPPED ]] && break
  sleep 3
done
jq -r '.tasks | sort_by(.start_time)[] | "  \(.task_key): \(.state.result_state // .state.life_cycle_state) (\((.execution_duration // 0) / 1000 | floor) s)"' <<<"$RJ" > build.log
OK=1; [[ "$(jq -r '.state.result_state' <<<"$RJ")" == SUCCESS ]] || OK=0

# Input checks that did not pass, with the next step for each (readiness_report), the counts by status and the resolved
# settings, in one query (each query costs a round trip).
CHECKS="(select * except (status), case when status = 'pass' and value is null and check_id in ('crm_tieout', 'immature_cohorts')
          then 'not checked' else status end as status from readiness_report)"
CHECK_SQL="select 1 as k, concat(upper(status), ' ', check_id, ': ', detail, coalesce(concat(' Next step: ', next_step), '')) as line
           from $CHECKS where status <> 'pass'"
if [[ $OK == 0 ]]; then
  cat build.log >&2
  echo "Build failed. Failed tasks: $(jq -r '[.tasks[] | select(.state.result_state == "FAILED") | .task_key] | join(", ")' <<<"$RJ")" >&2
  echo "=== input checks that did not pass (readiness_report in $CATALOG.$SCHEMA) ===" >&2
  OUT=$(scripts/dbsql "select line from ($CHECK_SQL) order by line" 2>/dev/null | tail -n +2 || true)
  echo "${OUT:-readiness_report was not written}" >&2
  exit 1
fi
cat build.log
OUT=$(scripts/dbsql "select line from (
  select 0 as k, concat('COUNTS ', (select concat_ws(', ', collect_list(concat(n, ' ', status))) from (select status, count(*) n from $CHECKS group by all order by status))) as line
  union all $CHECK_SQL
  union all select 2, concat('RES ', primary_outcome, '/', maturity_days) from run_settings) order by k, line" 2>/dev/null | tail -n +2 || true)
echo "=== input checks: $(grep '^COUNTS ' <<<"$OUT" | sed 's/^COUNTS //') ==="
grep -vE '^(COUNTS|RES) ' <<<"$OUT" || true

# A notebook ID is available after the first file sync. Refresh the generated link only when it changes.
REVIEW_ID=$(databricks workspace get-status "$ROOT/01_budget_review" -o json | jq -er '.object_id')
REVIEW_URL="$BASE/editor/notebooks/$REVIEW_ID"
REVIEW_URL_FILE="$(dirname "$OVR")/review-url"
if [[ ! -f "$REVIEW_URL_FILE" || "$(cat "$REVIEW_URL_FILE")" != "$REVIEW_URL" ]]; then
  echo "$REVIEW_URL" > "$REVIEW_URL_FILE"
  GENIE_LATER=1
fi

# When "auto" resolved another primary outcome or maturity_days than the deployed layout, regenerate and deploy again.
RES=$(grep '^RES ' <<<"$OUT" | sed 's/^RES //')
if [[ -n "$RES" && "$RES" != "$(cat "resources/generated/$TARGET.layout")" ]]; then
  jq --arg g "$RES" '. + {generated: $g}' "$OVR" > "$OVR.tmp" && mv "$OVR.tmp" "$OVR"
  GENIE_LATER=1
fi
if [[ $GENIE_LATER == 1 ]]; then
  echo "=== deploy again at ${SECONDS}s: Genie agent and dashboard ==="
  scripts/generate.sh "$TARGET" >/dev/null
  databricks bundle deploy -t "$TARGET" "${EXTRA[@]+"${EXTRA[@]}"}"
  SUM=$(databricks bundle summary -t "$TARGET" "${EXTRA[@]+"${EXTRA[@]}"}" -o json)
fi

# --- Next steps. --------------------------------------------------------------------------------------------------
echo "=== done in ${SECONDS}s ==="
jq -r '"Budget review dashboard: \(.resources.dashboards.next_dollar_dashboard.url // "-")"' <<<"$SUM"
echo "Interactive stress test (Run all): $REVIEW_URL"
echo "Company setup: $BASE/#workspace$ROOT/02_company_setup"
jq -r '"Genie agent: \(.resources.genie_spaces.next_dollar_genie.url // "-")"' <<<"$SUM"
jq -r '.resources.jobs | to_entries[] | "Job \(.key): \(.value.url)"' <<<"$SUM"
echo "Full test suite (optional): databricks bundle run next_dollar_verify -t $TARGET"
