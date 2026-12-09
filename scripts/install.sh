#!/usr/bin/env bash
# One-command install: deploy the bundle, build the tables, then deploy again so the Genie agent
# (which needs its tables to exist) is created.
# Usage: scripts/install.sh [target] [extra bundle flags, e.g. --var catalog=main]
# Targets: demo (synthetic sample, default), criteo (case study), custom (your own input_* tables).
# The full test and claims suite is a separate job: databricks bundle run next_dollar_verify -t <target>
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-demo}"; shift || true
SECONDS=0

echo "=== deploy ($TARGET) ==="
# The first deploy on a fresh schema fails only on the Genie agent, because its tables don't exist yet.
if ! databricks bundle deploy -t "$TARGET" "$@" 2>deploy.err; then
  if grep -q "genie_spaces" deploy.err; then
    echo "Genie agent waits for tables; continuing."
  else
    cat deploy.err >&2; rm -f deploy.err; exit 1
  fi
fi
rm -f deploy.err

echo "=== build ($TARGET) at ${SECONDS}s: load inputs, model, planner, stored scenarios, smoke test ==="
# The run prints every SQL task's query text; keep that in build.log and show the progress lines only.
if ! databricks bundle run next_dollar_build -t "$TARGET" "$@" >build.log 2>&1; then
  tail -40 build.log >&2; echo "Build failed; full output in build.log" >&2; exit 1
fi
grep -E '^(Run URL|[0-9]{4}-[0-9]{2}-[0-9]{2} )' build.log || true

echo "=== deploy again at ${SECONDS}s: Genie agent ==="
databricks bundle deploy -t "$TARGET" "$@"

echo "=== done in ${SECONDS}s. Full test suite (optional): databricks bundle run next_dollar_verify -t $TARGET ==="
databricks bundle summary -t "$TARGET" "$@"
