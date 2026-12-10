#!/usr/bin/env bash
# Turn schema-level anomaly detection (freshness and completeness per table) on or off for the schema that holds your
# source tables (the connector output your input_* views read). Optional; not part of any job. See docs/monitoring.md.
# Usage: scripts/enable_anomaly_detection.sh <catalog.schema> [--disable] [--target <bundle target>]
# Needs MANAGE on the schema or its catalog. Billed as serverless DBUs under DATA_QUALITY_MONITORING.
set -euo pipefail
cd "$(dirname "$0")/.."
FULL="${1:-}"; shift || true
DISABLE=false; TARGET=custom
while [[ $# -gt 0 ]]; do
  case "$1" in
    --disable) DISABLE=true ;;
    --target) TARGET="$2"; shift ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[[ "$FULL" == *.* ]] || { echo "Usage: scripts/enable_anomaly_detection.sh <catalog.schema> [--disable] [--target <bundle target>]" >&2; exit 2; }

# Refuse the accelerator's own schema: it holds views (not monitored) and tables rebuilt on every run.
OWN=$(databricks bundle validate -t "$TARGET" -o json 2>/dev/null | jq -r '"\(.variables.catalog.value).\(.variables.schema.value)"' || true)
for t in demo criteo custom messy; do
  s=$(databricks bundle validate -t "$t" -o json 2>/dev/null | jq -r '"\(.variables.catalog.value).\(.variables.schema.value)"' || true)
  if [[ "$FULL" == "$s" || "$FULL" == "$OWN" ]]; then
    echo "Point this at the schema that holds your source tables. Anomaly detection does not monitor views, and the accelerator's own tables are rebuilt on every run." >&2
    exit 1
  fi
done

SCHEMA_ID=$(databricks schemas get "$FULL" -o json | jq -r '.schema_id')
[[ -n "$SCHEMA_ID" && "$SCHEMA_ID" != null ]] || { echo "schema $FULL not found" >&2; exit 1; }

if $DISABLE; then
  databricks data-quality delete-monitor schema "$SCHEMA_ID"
  echo "Anomaly detection is off for $FULL."
  exit 0
fi

databricks data-quality create-monitor --json '{"object_type": "schema", "object_id": "'"$SCHEMA_ID"'", "anomaly_detection_config": {}}' -o json \
  | jq -r '"monitor created: object_type \(.object_type), object_id \(.object_id)"'
cat <<EOF
Anomaly detection is on for $FULL (schema_id $SCHEMA_ID).
- Results: Catalog Explorer > $FULL > Details (data quality), and the system table system.data_quality_monitoring.table_results.
- The first scan takes time. Tables are checked for freshness and completeness; views are not monitored.
- Cost: serverless DBUs under DATA_QUALITY_MONITORING, billed to this workspace.
- Turn it off: scripts/enable_anomaly_detection.sh $FULL --disable
EOF
