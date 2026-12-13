#!/usr/bin/env bash
# Write the Genie agent and dashboard definitions of one target as build output:
#   resources/generated/<target>.geniespace.json and resources/generated/<target>.lvdash.json
# databricks.yml reads both files. scripts/install.sh runs this before each deploy. Run it yourself before a plain
# `databricks bundle deploy`. The folder is not in git.
# Usage: scripts/generate.sh <target>
# Values: catalog and schema come from .databricks/bundle/<target>/variable-overrides.json (scripts/install.sh writes
# it), else from the target defaults below. The environment variables ND_CATALOG, ND_SCHEMA, ND_PRIMARY and
# ND_MATURITY override them. The dashboard layout needs the resolved primary outcome; "auto" is resolved by the build,
# so scripts/install.sh regenerates and deploys again when the build resolves another value.
# Keep the target table in step with the targets in databricks.yml; scripts/check_static.sh compares them.
set -euo pipefail
cd "$(dirname "$0")/.."
T="${1:?usage: scripts/generate.sh <target>}"
# target: dataset, default schema, currency, primary outcome, maturity days
case "$T" in
  demo)   D=demo;   S=next_dollar_demo;   C=USD;  P=value;  M=45 ;;
  criteo) D=criteo; S=next_dollar;        C=none; P=booked; M=0 ;;
  custom) D=custom; S=next_dollar_custom; C=USD;  P=auto;   M=auto ;;
  messy)  D=demo;   S=next_dollar_messy;  C=USD;  P=value;  M=45 ;;
  loop)   D=demo;   S=next_dollar_loop;   C=USD;  P=value;  M=45 ;;
  *) echo "generate.sh: unknown target $T" >&2; exit 1 ;;
esac
OVR=".databricks/bundle/$T/variable-overrides.json"
saved() { [[ -f "$OVR" ]] && jq -r --arg k "$1" '.[$k] // empty' "$OVR" || true; }
CAT="${ND_CATALOG:-$(saved catalog)}"; CAT="${CAT:-workspace}"
SCH="${ND_SCHEMA:-$(saved schema)}"; SCH="${SCH:-$S}"
CUR="$(saved currency)"; CUR="${CUR:-$C}"
# "generated" holds the primary outcome and maturity_days that the last build resolved (scripts/install.sh saves it).
GEN="$(saved generated)"
PRI="${ND_PRIMARY:-${GEN%%/*}}"; PRI="${PRI:-$P}"
MAT="${ND_MATURITY:-${GEN##*/}}"; MAT="${MAT:-$M}"
# Before the first build, "auto" is not resolved yet: lay out the dashboard for booked conversions.
[[ "$PRI" == auto ]] && PRI=booked
[[ "$MAT" == auto ]] && MAT=0
mkdir -p resources/generated
python3 scripts/build_genie.py --catalog "$CAT" --schema "$SCH" --dataset "$D" --currency "$CUR" > "resources/generated/$T.geniespace.json"
# Workspace-specific links stay in the ignored deployment folder.
REVIEW_URL_FILE="$(dirname "$OVR")/review-url"
REVIEW_URL=""
if [[ -f "$REVIEW_URL_FILE" ]]; then REVIEW_URL=$(cat "$REVIEW_URL_FILE"); fi
python3 scripts/build_dashboard.py --notebook-url "$REVIEW_URL" --dataset "$D" --primary "$PRI" --maturity-days "$MAT" --currency "$CUR" > "resources/generated/$T.lvdash.json"
echo "generated: resources/generated/$T.{geniespace,lvdash}.json for $CAT.$SCH (dataset $D, primary $PRI, maturity $MAT, currency $CUR)"
echo "$PRI/$MAT" > "resources/generated/$T.layout"
