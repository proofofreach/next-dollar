#!/usr/bin/env bash
# Static checks, no workspace needed except for `bundle validate`. Exits 0 only when every check holds.
# Usage: scripts/check_static.sh
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
ok()  { echo "pass: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

# 1. Genie definitions: benchmarks do not repeat examples; regression questions are well formed.
for d in demo criteo custom; do
  if out=$(python3 scripts/build_genie.py --check --dataset "$d" 2>&1); then ok "build_genie --check $d: $out"; else bad "build_genie --check $d"; echo "$out"; fi
done

# 2. AI isolation by source: the build path never calls an AI function. The pattern matches calls (name and an
#    opening parenthesis), so the method names 'ai_similarity' and 'vector_search' in campaign_map comments do not match.
hits=$(grep -nE "(ai_query|ai_similarity|ai_classify|ai_gen|ai_embed|vector_search)[[:space:]]*\\(" -r src/core src/readiness src/sample/generate_synthetic.sql \
         src/mapping/10_map.sql src/mapping/20_propose_lexical.sql src/mapping/22_auto_approve.sql src/tests/smoke.sql src/tests/smoke_demo.sql)
[[ -z "$hits" ]] && ok "no AI function in the build path" || { bad "AI function in the build path"; echo "$hits"; }

# 3. Persistent tables are never replaced, dropped or truncated.
hits=$(grep -rnE "(create or replace table|drop table|truncate table)[^;]*\b(campaign_map|readiness_reference|setup_drafts|ai_run_log)\b" src scripts \
         | grep -v "^scripts/check_static.sh:")
[[ -z "$hits" ]] && ok "persistent tables are create-if-not-exists only" || { bad "persistent table replaced, dropped or truncated"; echo "$hits"; }

# 4. No hidden pipelines: materialized views and streaming tables only in the readiness pipeline.
hits=$(grep -rniE "create (or refresh )?(materialized view|streaming table)" src --include='*.sql' | grep -v "^src/readiness/pipeline/readiness.sql:")
[[ -z "$hits" ]] && ok "materialized views only in src/readiness/pipeline/readiness.sql" || { bad "materialized view or streaming table outside the pipeline"; echo "$hits"; }

# 5. Reserved premium variables: no file reads them.
hits=$(grep -rnE "premium_(connectors|app|marketplace)" src scripts resources | grep -v "^scripts/check_static.sh:")
[[ -z "$hits" ]] && ok "premium_* variables are not read" || { bad "a file reads a premium_* variable"; echo "$hits"; }

# 6. The false claim is gone.
hits=$(grep -rn --exclude-dir=.git --exclude-dir=.databricks --exclude=check_static.sh "puts their output to work" .)
[[ -z "$hits" ]] && ok "no 'puts their output to work'" || { bad "false claim present"; echo "$hits"; }

# 7. Wording: booked numbers are never called real or true. Allowed: trap questions, their regression variants and the
#    instructions about them (scripts/build_genie.py and the generated Genie JSON), the lint names in src/genie_regression.py.
hits=$(grep -rniE "\b(real|true) (conversions?|cpa|pipeline|numbers?|opportunit|cost)" README.md docs resources scripts src \
         | grep -vE "^(scripts/build_genie\.py:|resources/genie/|src/genie_regression\.py:|scripts/check_static\.sh:)")
[[ -z "$hits" ]] && ok "no 'real/true <number>' wording outside trap questions" || { bad "real/true wording"; echo "$hits"; }

# 8. The bundle validates on every target.
for t in demo criteo custom messy; do
  if out=$(databricks bundle validate -t "$t" 2>&1); then ok "bundle validate -t $t"; else bad "bundle validate -t $t"; echo "$out" | grep -i error; fi
done

[[ $fail -eq 0 ]] && echo "check_static: all checks pass" || echo "check_static: FAILED"
exit $fail
