#!/usr/bin/env bash
# One-command install: deploy the bundle, build the tables, then deploy again so the Genie agent
# (which needs its tables to exist) is created.
# Usage: scripts/install.sh [target] [extra bundle flags, e.g. --var catalog=main]
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-demo}"; shift || true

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

echo "=== build ($TARGET): load inputs, model, planner, truth scoring, tests ==="
databricks bundle run next_dollar_build -t "$TARGET" "$@"

echo "=== deploy again: Genie agent ==="
databricks bundle deploy -t "$TARGET" "$@"

echo "=== done ==="
databricks bundle summary -t "$TARGET" "$@"
