#!/usr/bin/env bash
# Static checks, no workspace needed except for `bundle validate`. Exits 0 only when every check holds.
# Usage: scripts/check_static.sh
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
# The Genie and dashboard definitions are build output (scripts/generate.sh); bundle validate needs them.
for t in demo criteo custom messy loop; do scripts/generate.sh "$t" >/dev/null || { echo "FAIL: generate.sh $t"; exit 1; }; done
ok()  { echo "pass: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

# 1. Genie definitions: benchmarks do not repeat examples; regression questions are well formed.
for d in demo criteo custom; do
  if out=$(python3 scripts/build_genie.py --check --dataset "$d" 2>&1); then ok "build_genie --check $d: $out"; else bad "build_genie --check $d"; echo "$out"; fi
done

# 2. AI isolation by source: the build path never calls an AI function. The pattern matches calls (name and an
#    opening parenthesis), so the method names 'ai_similarity' and 'vector_search' in campaign_map comments do not match.
hits=$(grep -nE "(ai_query|ai_similarity|ai_classify|ai_gen|ai_embed|vector_search)[[:space:]]*\\(" -r src/core src/readiness src/sample/generate_synthetic.sql \
         src/mapping/10_map.sql src/mapping/20_propose_lexical.sql src/mapping/22_auto_approve.sql src/tests/smoke.sql src/sample/truth_scoring.sql)
[[ -z "$hits" ]] && ok "no AI function in the build path" || { bad "AI function in the build path"; echo "$hits"; }

# 3. Persistent tables are never replaced, dropped or truncated.
hits=$(grep -rnE --exclude-dir=__pycache__ "(create or replace table|drop table|truncate table)[^;]*\b(campaign_map|readiness_reference|setup_drafts|ai_run_log|plan_ledger|plan_ledger_lines|install_state)\b" src scripts \
         | grep -v "^scripts/check_static.sh:")
[[ -z "$hits" ]] && ok "persistent tables are create-if-not-exists only" || { bad "persistent table replaced, dropped or truncated"; echo "$hits"; }

# 4. No pipelines: no materialized view and no streaming table anywhere under src. The gate is SQL on the warehouse.
hits=$(grep -rniE --exclude-dir=__pycache__ "(materialized view|streaming table)" src)
[[ -z "$hits" ]] && ok "no materialized view or streaming table under src" || { bad "materialized view or streaming table under src"; echo "$hits"; }

# 5. Reserved premium variables: no file reads them.
hits=$(grep -rnE --exclude-dir=__pycache__ "premium_(connectors|app|marketplace)" src scripts resources | grep -v "^scripts/check_static.sh:")
[[ -z "$hits" ]] && ok "premium_* variables are not read" || { bad "a file reads a premium_* variable"; echo "$hits"; }

# 6. The false claim is gone.
# Previous check logs quote the banned phrase. Scan every release source, including
# untracked additions, without traversing ignored local datasets or test output.
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  hits=$(git grep -n --untracked -F "puts their output to work" -- . ':!scripts/check_static.sh')
else
  hits=$(grep -rn --exclude-dir=.databricks --exclude-dir=data --exclude=check_static.sh "puts their output to work" .)
fi
scan_status=$?
(( scan_status <= 1 )) || bad "cannot scan sources for the withdrawn claim"
[[ -z "$hits" ]] && ok "withdrawn claim absent" || { bad "false claim present"; echo "$hits"; }

# 7. Wording: booked numbers are never called real or true. Allowed: trap questions, their regression variants and the
#    instructions about them (scripts/build_genie.py and the generated Genie JSON), the lint names in src/genie_regression.py.
hits=$(grep -rniE --exclude-dir=__pycache__ "\b(real|true) (conversions?|cpa|pipeline|numbers?|opportunit|cost)" README.md docs resources scripts src \
         | grep -vE "^(scripts/build_genie\.py:|resources/genie/|resources/generated/|src/genie_regression\.py:|scripts/check_static\.sh:)")
[[ -z "$hits" ]] && ok "no 'real/true <number>' wording outside trap questions" || { bad "real/true wording"; echo "$hits"; }

# 8. The bundle validates on every target, and the target table in scripts/generate.sh matches databricks.yml.
for t in demo criteo custom messy loop; do
  if out=$(databricks bundle validate -t "$t" -o json); then
    ok "bundle validate -t $t"
    want=$(jq -r '.variables | "\(.dataset.value) \(.currency.value) \(.primary_outcome.value) \(.maturity_days.value)"' <<<"$out")
    got=$(ND_CATALOG=x ND_SCHEMA=y bash -c "scripts/generate.sh $t" | sed -E 's/.*dataset ([a-z]+), primary ([a-z]+), maturity ([a-z0-9]+), currency ([A-Za-z]+).*/\1 \4 \2 \3/')
    raw=$(grep -E "^  $t\)" scripts/generate.sh | sed -E 's/.*C=([A-Za-z]+);.*P=([a-z]+);.*M=([a-z0-9]+) .*/\1 \2 \3/')
    gd=$(grep -E "^  $t\)" scripts/generate.sh | sed -E 's/.*D=([a-z]+);.*/\1/')
    [[ "$want" == "$gd $raw" ]] && ok "generate.sh target $t matches databricks.yml ($want)" || bad "generate.sh target $t: '$gd $raw' <> databricks.yml '$want'"
  else bad "bundle validate -t $t"; echo "$out" | grep -i error; fi
done
for t in demo criteo custom messy loop; do scripts/generate.sh "$t" >/dev/null; done

# 9. Docs: every relative link and image path in README.md and docs/*.md exists;
#    README.md has at most 120 lines, the first install command in its first 25 lines, and no table longer than 6 rows.
out=$(python3 - <<'PY'
import os, re, sys
bad = []
for f in ["README.md"] + sorted("docs/" + x for x in os.listdir("docs") if x.endswith(".md")):
    base = os.path.dirname(f)
    text = re.sub(r"```.*?```", "", open(f).read(), flags=re.S)
    for m in re.finditer(r"!?\[[^\]]*\]\(([^)\s]+)\)", text):
        t = m.group(1).split("#")[0]
        if not t or re.match(r"^[a-z]+:", t):
            continue
        p = os.path.normpath(os.path.join(base, t))
        if not os.path.exists(p):
            bad.append(f"{f}: {m.group(1)}")
r = open("README.md").read().split("\n")
if len(r) > 120: bad.append(f"README.md has {len(r)} lines (max 120)")
if not any("scripts/install.sh" in l for l in r[:25]): bad.append("README.md: no install command in the first 25 lines")
rows = 0
for l in r + [""]:
    if l.startswith("|"):
        rows += 1
    else:
        if rows - 2 > 6: bad.append(f"README.md: a table has {rows - 2} rows (max 6)")
        rows = 0
for b in bad: print("BAD " + b)
sys.exit(1 if bad else 0)
PY
) && ok "docs links resolve; README shape ($(wc -l < README.md | tr -d ' ') lines)" || bad "docs links or README shape"
[[ -n "$out" ]] && echo "$out"

[[ $fail -eq 0 ]] && echo "check_static: all checks pass" || echo "check_static: FAILED"
exit $fail
