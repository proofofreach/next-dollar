#!/usr/bin/env bash
# Optional: Vector Search (AI Search) candidates for mapping proposals. Manual; not part of any job. See docs/mapping.md.
# Usage: scripts/setup_vector_search.sh [target]   (default demo; run the target's build first)
# 1. Reuses the AI Search endpoint named by the target's vector_search_endpoint, or creates a STANDARD one.
#    Free Edition allows one endpoint with one search unit and no Direct Vector Access index, so this is a Delta Sync index.
# 2. Builds map_source_texts (change data feed on) and a Delta Sync index <catalog>.<schema>.map_source_index on it,
#    embedded with embedding_endpoint, triggered sync. Waits until the index is online.
# 3. Prints how to delete both.
# A Delta Sync index runs its own sync pipeline. Then run the setup job with enable_vector_search=true:
#   databricks bundle run next_dollar_setup -t <target> --params enable_vector_search=true
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-demo}"
VARS=$(databricks bundle validate -t "$TARGET" -o json | jq '.variables')
v() { jq -r --arg k "$1" '.[$k].value // .[$k].default // empty' <<<"$VARS"; }
CATALOG=$(v catalog); SCHEMA=$(v schema); EP=$(v vector_search_endpoint); EMB=$(v embedding_endpoint)
INDEX="$CATALOG.$SCHEMA.map_source_index"
echo "target $TARGET: endpoint $EP, index $INDEX, embedding model $EMB"

echo "=== 1. endpoint ==="
if databricks vector-search-endpoints get-endpoint "$EP" -o json >/dev/null 2>&1; then
  echo "reusing endpoint $EP"
else
  databricks vector-search-endpoints create-endpoint "$EP" STANDARD --no-wait -o json >/dev/null
  echo "creating endpoint $EP (this can take several minutes)"
fi
SECONDS=0
while :; do
  st=$(databricks vector-search-endpoints get-endpoint "$EP" -o json 2>/dev/null | jq -r '.endpoint_status.state // empty') || st=""
  [[ "$st" == ONLINE ]] && break
  [[ "$st" == OFFLINE || "$st" == *FAIL* ]] && { echo "endpoint state: $st" >&2; exit 1; }
  (( SECONDS > 1800 )) && { echo "endpoint not online after 30 minutes (state: $st)" >&2; exit 1; }
  sleep 20
done
echo "endpoint online after ${SECONDS}s"

echo "=== 2. source table and index ==="
DBSQL_CATALOG="$CATALOG" DBSQL_SCHEMA="$SCHEMA" \
  DBSQL_WAREHOUSE="$(v warehouse_id)" scripts/dbsql -f src/mapping/15_source_texts.sql
if databricks vector-search-indexes get-index "$INDEX" -o json >/dev/null 2>&1; then
  echo "index exists; syncing"
  databricks vector-search-indexes sync-index "$INDEX"
else
  databricks vector-search-indexes create-index --json "$(jq -n \
    --arg name "$INDEX" --arg ep "$EP" --arg src "$CATALOG.$SCHEMA.map_source_texts" --arg emb "$EMB" \
    '{name: $name, endpoint_name: $ep, primary_key: "source_campaign_id", index_type: "DELTA_SYNC",
      delta_sync_index_spec: {source_table: $src, pipeline_type: "TRIGGERED",
      embedding_source_columns: [{name: "source_text", embedding_model_endpoint_name: $emb}],
      columns_to_sync: ["source_campaign_id", "source_text"]}}')" -o json >/dev/null
  echo "index created"
fi
SECONDS=0
while :; do
  ready=$(databricks vector-search-indexes get-index "$INDEX" -o json 2>/dev/null | jq -r '.status.ready // false') || ready=false
  [[ "$ready" == true ]] && break
  (( SECONDS > 1800 )) && { echo "index not ready after 30 minutes" >&2; exit 1; }
  sleep 20
done
echo "index online after ${SECONDS}s"

echo "=== 3. next steps ==="
echo "Run: databricks bundle run next_dollar_setup -t $TARGET --params enable_vector_search=true"
echo "Delete: databricks vector-search-indexes delete-index $INDEX"
echo "        databricks vector-search-endpoints delete-endpoint $EP"
echo "        DBSQL_SCHEMA=$SCHEMA scripts/dbsql 'drop table if exists map_source_texts'"
