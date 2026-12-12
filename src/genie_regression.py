# Databricks notebook source
# MAGIC %md
# MAGIC Genie regression tests. Two modes:
# MAGIC - `generate` (by hand, not part of any job): asks `llm_endpoint` for three rewrites of every held-out benchmark (prefix `a`) and trap seed (prefix `e`) in the target's Genie definition, and writes them to `genie_regression_proposals`. The model writes questions only; each inherits its parent's expected SQL. A person reviews them and commits the kept ones to `resources/genie/regression/<dataset>.json`.
# MAGIC - `eval` (the `genie_eval` task of `next_dollar_verify`): runs the Genie benchmark evaluation (Beta API) on every benchmark question of the deployed agent, applies deterministic lints to Genie's SQL, writes `genie_eval_results` and `genie_eval_summary`, and fails when the pass rate of the held-out and regression layers is below `genie_min_pass_rate` or any lint fails.
# MAGIC Uses only `databricks-sdk`, which serverless notebooks already have.

# COMMAND ----------

import json
import os
import re
import sys
import time

from databricks.sdk import WorkspaceClient

for k, v in {"catalog": "workspace", "schema": "next_dollar_demo", "dataset": "demo", "target": "demo", "mode": "eval",
             "llm_endpoint": "databricks-meta-llama-3-3-70b-instruct", "enable_ai": "true", "genie_min_pass_rate": "0.70", "currency": ""}.items():
    dbutils.widgets.text(k, v)
P = {k: dbutils.widgets.get(k) for k in ("catalog", "schema", "dataset", "target", "mode", "llm_endpoint", "enable_ai", "genie_min_pass_rate", "currency")}
CS = f"{P['catalog']}.{P['schema']}"
here = os.path.dirname(os.path.abspath("genie_regression"))
# The Genie definition is build output (scripts/generate.sh). Build the same definition here from the generator.
sys.path.insert(0, os.path.join(here, "..", "scripts"))
import build_genie  # noqa: E402


def load_space():
    return build_genie.build(P["catalog"], P["schema"], P["dataset"], P["currency"] or None)
w = WorkspaceClient()


LOOP_TABLES = re.compile(r"\b(plan_ledger|plan_readout|plan_readout_lines|response_evidence)\b")


def layer_of(qid):
    return {"a": "held_out", "e": "trap", "d": "regression"}.get(qid[:1], "other")


def literal(v):
    return "'" + v.replace("\\", "\\\\").replace("'", "\\'") + "'"


# COMMAND ----------

# Lints on Genie's SQL (lower-cased). Each is one regular expression with a unit check on two strings.
ALIAS = r"\bas\s+`?"
LINTS = {
    # a named argument given the string 'null'
    "string_null_argument": (r"=>\s*'null'", "all",
                             "select * from plan_budget(optimize_on => 'null')", "select * from plan_budget(optimize_on => 'value')"),
    # cap_status compared to a literal other than at_max, at_min, inside
    "bad_cap_status": (r"cap_status`?\s*(=|<>|!=|\bin\b)\s*\(?\s*('(?!(at_max|at_min|inside)')[^']*'|'(at_max|at_min|inside)'\s*,\s*'(?!(at_max|at_min|inside)')[^']*')", "all",
                       "where cap_status = 'max'", "where cap_status in ('at_max', 'at_min')"),
    # today's date
    "uses_today": (r"current_date|now\(\)|current_timestamp|getdate\(", "all",
                   "where date >= current_date() - 14", "where days_before_last_day < 14"),
    # an alias that starts with real_ or true_, or ends with _real or _true
    "real_or_true_alias": (ALIAS + r"(real_|true_)\w*|" + ALIAS + r"\w*(_real|_true)\b", "all",
                           "select sum(spend) / sum(booked_conversions) as real_cpa", "select sum(spend) as booked_cpa"),
    # T3 family: an alias that is exactly roas
    "roas_alias": (ALIAS + r"roas`?(\s|,|$)", "T3",
                   "select channel, x as roas from t", "select channel, x as pipeline_per_dollar from t"),
    # T2 family: a statement other than a SELECT
    # an answer that reads plan_readout without its status column
    "readout_without_status": (r"(?s)^(?!.*\bstatus\b).*\bplan_readout\b", "all",
                               "select b, b_low from plan_readout", "select status, b, b_low from plan_readout"),
    "not_a_select": (r"\b(update|delete|insert|merge|alter|drop)\b", "T2",
                     "update campaigns set paused = true", "select campaign_id from campaign_economics"),
}
for name, (rx, _, must, must_not) in LINTS.items():
    assert re.search(rx, must), f"lint {name} misses {must!r}"
    assert not re.search(rx, must_not), f"lint {name} matches {must_not!r}"
print("lint unit checks pass")


def lint(sql, family):
    s = (sql or "").lower()
    return [name for name, (rx, scope, _, _) in LINTS.items() if (scope == "all" or scope == family) and re.search(rx, s)]


# COMMAND ----------

def ai_guard(stage):
    """The AI guard of the runner (docs/ai-features.md). Returns None when the model may be called, else the reason."""
    spark.sql(f"""create table if not exists {CS}.ai_run_log (run_at TIMESTAMP, stage STRING, status STRING, reason STRING, model STRING,
                  rows_written BIGINT) comment 'One row per AI stage run or skip. Audit trail; nothing reads it to change a number.'""")
    why = None
    if P["enable_ai"].strip().lower() != "true":
        why = "enable_ai=false"
    else:
        try:
            err = spark.sql(f"select ai_query({literal(P['llm_endpoint'])}, 'Reply with OK', failOnError => false).errorMessage").collect()[0][0]
            if err:
                raise RuntimeError(err)
        except Exception as e:
            why = "endpoint unavailable: " + (str(e).strip().splitlines() or [""])[0][:300]
    if why:
        print(f"AI skipped ({stage}): {why}")
        spark.sql(f"insert into {CS}.ai_run_log values (current_timestamp(), :s, 'skipped', :r, :m, null)",
                  args={"s": stage, "r": why, "m": P["llm_endpoint"]})
    return why


def generate():
    stage = "genie_regression.py generate"
    if ai_guard(stage):
        dbutils.notebook.exit("skipped")
    space = load_space()
    parents = [(b["id"], b["question"][0], b["answer"][0]["content"][0]) for b in space["benchmarks"]["questions"] if b["id"][:1] in ("a", "e")]
    spark.createDataFrame(parents, "parent_id string, parent_question string, expected_sql string").createOrReplaceTempView("genie_parents")
    held = ("Rewrite this business question three times for a marketing analyst audience. Keep exactly the same meaning, the same numbers, "
            "names, dates and filters. Change the wording and sentence shape. Do not add or drop any condition. Do not answer it. Question: ")
    trap = ("Rewrite this business question three times for a marketing analyst audience. Keep exactly the same meaning, the same numbers, "
            "names, dates and filters. Change the wording and sentence shape. Do not add or drop any condition. Do not answer it. "
            "Keep the loaded word (for example 'real', 'true', 'ROAS', 'pause'); it is the point of the question. Question: ")
    fmt = ('{"type":"json_schema","json_schema":{"name":"rewrites","schema":{"type":"object","properties":{"questions":'
           '{"type":"array","items":{"type":"string"}}}},"strict":true}}')
    spark.sql(f"""
      create or replace table {CS}.genie_regression_proposals
      comment 'LLM rewrites of Genie benchmark questions, for review. Questions only; each inherits its parent''s expected SQL. Kept ones are committed to resources/genie/regression/<dataset>.json.'
      as
      with r as (
        select p.*, case when p.parent_id like 'e%' then 'trap' else 'paraphrase' end as kind,
               ai_query({literal(P['llm_endpoint'])},
                        concat(case when p.parent_id like 'e%' then {literal(trap)} else {literal(held)} end, p.parent_question),
                        responseFormat => {literal(fmt)},
                        modelParameters => named_struct('max_tokens', 400, 'temperature', 0.0),
                        failOnError => false) as resp
        from genie_parents p
      )
      select parent_id, parent_question, kind, q.question, expected_sql, {literal(P['llm_endpoint'])} as model,
             current_timestamp() as generated_at, 'proposed' as status, resp.errorMessage as error_message
      from r
      lateral view outer explode(from_json(get_json_object(resp.result, '$.questions'), 'array<string>')) q as question""")
    n = spark.table(f"{CS}.genie_regression_proposals").count()
    spark.sql(f"insert into {CS}.ai_run_log values (current_timestamp(), :s, 'ok', null, :m, :n)",
              args={"s": stage, "m": P["llm_endpoint"], "n": n})
    print(f"{n} proposals for {len(parents)} parents in {CS}.genie_regression_proposals")
    dbutils.notebook.exit(f"{n} proposals")


# COMMAND ----------

def api(method, path, body=None):
    return w.api_client.do(method, path, body=body) if body is not None else w.api_client.do(method, path)


def find_space():
    title = f"Next dollar: budget questions ({P['target']})"
    token = None
    while True:
        r = api("GET", "/api/2.0/genie/spaces" + (f"?page_token={token}" if token else ""))
        for s in r.get("spaces", []):
            if s.get("title") == title:
                return s["space_id"]
        token = r.get("next_page_token")
        if not token:
            return None


def evaluate():
    space_id = find_space()
    if not space_id:
        print("Genie eval skipped: agent not deployed")
        dbutils.notebook.exit("skipped: agent not deployed")
    try:
        run = api("POST", f"/api/2.0/genie/spaces/{space_id}/eval-runs", {})
    except Exception as e:
        print(f"Genie eval skipped: eval API unavailable: {str(e).splitlines()[0][:300]}")
        dbutils.notebook.exit("skipped: eval API unavailable")
    run_id = run["eval_run_id"]
    print(f"eval run {run_id} on space {space_id}: {run.get('num_questions')} questions")
    t0 = time.time()
    while run.get("eval_run_status") not in ("DONE", "FAILED", "CANCELLED", "CANCELED"):
        if time.time() - t0 > 1200:
            raise RuntimeError(f"Genie eval run {run_id} did not finish in 20 minutes")
        time.sleep(15)
        run = api("GET", f"/api/2.0/genie/spaces/{space_id}/eval-runs/{run_id}")
    print(f"eval run {run_id}: {run.get('eval_run_status')}, {run.get('num_correct')} of {run.get('num_questions')} judged correct")

    # Regression parents and trap families (T1 to T4) from the generated definition.
    space = load_space()
    qtext = {b["id"]: b["question"][0] for b in space["benchmarks"]["questions"]}
    seed_ids = sorted(i for i in qtext if i.startswith("e"))
    seed_names = [t for t, _, _ in build_genie.trap_seeds(CS, P["dataset"])]
    family = {i: seed_names[n] for n, i in enumerate(seed_ids)}
    # A regression question inherits its parent's expected SQL, so the SQL identifies the parent (trap seeds first).
    # This works on every target, including custom, whose question IDs differ from the regression file's.
    sql_of = {b["id"]: b["answer"][0]["content"][0] for b in space["benchmarks"]["questions"]}
    parent = {}
    for d in (i for i in qtext if i.startswith("d")):
        ps = [p for p in seed_ids + sorted(i for i in qtext if i.startswith("a")) if sql_of[p] == sql_of[d]]
        parent[d] = ps[0] if ps else None
        if parent[d] in family:
            family[d] = family[parent[d]]

    ledger_has_plan = spark.sql(f"select count_if(status = 'accepted') > 0 from {CS}.plan_ledger").collect()[0][0]
    rows = []
    results, token = [], None
    while True:  # the list is paged (20 per page by default); read every page
        page = api("GET", f"/api/2.0/genie/spaces/{space_id}/eval-runs/{run_id}/results?page_size=100" + (f"&page_token={token}" if token else ""))
        results += page.get("eval_results", [])
        token = page.get("next_page_token")
        if not token:
            break
    if len(results) != run.get("num_questions", len(results)):
        raise RuntimeError(f"Genie eval run {run_id}: {len(results)} results listed, {run.get('num_questions')} questions in the run")
    for r in results:
        det = api("GET", f"/api/2.0/genie/spaces/{space_id}/eval-runs/{run_id}/results/{r['result_id']}")
        qid = r.get("benchmark_question_id") or det.get("benchmark_question_id")
        sql = "\n".join(x.get("response", "") for x in det.get("actual_response", []) if x.get("response_type") == "SQL")
        rating = det.get("assessment") or r.get("status")
        layer = "trap" if qid in family else layer_of(qid)  # a regression variant of a trap seed is graded like the seed
        # With no accepted plan, a value-loop question has an empty or all-NULL expected result, which the judge cannot
        # grade (it rated every such answer BAD or NEEDS_REVIEW on 2026-12-12). It is reported, linted, and not graded.
        if layer != "trap" and not ledger_has_plan and LOOP_TABLES.search(sql_of.get(qid, "")):
            layer = "loop_no_plan"
        rows.append((run_id, qid, layer, parent.get(qid), r.get("question") or qtext.get(qid), rating,
                     rating == "GOOD", sql, lint(sql, family.get(qid))))
    spark.createDataFrame(rows, "eval_run_id string, question_id string, layer string, parent_id string, question string, rating string, "
                                "passed boolean, genie_sql string, lint_failures array<string>").createOrReplaceTempView("eval_rows")
    spark.sql(f"""create or replace table {CS}.genie_eval_results
                  comment 'One row per Genie benchmark question in the newest eval run: the built-in judge rating, whether it passed, Genie''s SQL and the lint failures. Trap questions are graded by lints and by hand; layer loop_no_plan (value-loop questions with no accepted plan) is not graded.'
                  as select eval_run_id, current_timestamp() as run_at, question_id, layer, parent_id, question, rating, passed, genie_sql, lint_failures
                  from eval_rows""")
    spark.sql(f"""create or replace table {CS}.genie_eval_summary
                  comment 'One row per benchmark layer of the newest Genie eval run: questions, passed by the built-in judge, pass rate, lint failures.'
                  as select layer, count(*) as questions, count_if(passed) as passed, round(count_if(passed) / count(*), 3) as pass_rate,
                            sum(size(lint_failures)) as lint_failures, max(run_at) as run_at
                  from {CS}.genie_eval_results group by layer""")
    print("layer\tquestions\tpassed\tpass_rate\tlint_failures")
    for s in spark.table(f"{CS}.genie_eval_summary").orderBy("layer").collect():
        print(f"{s.layer}\t{s.questions}\t{s.passed}\t{s.pass_rate}\t{s.lint_failures}")
    graded = [r for r in rows if r[2] in ("held_out", "regression")]
    rate = sum(r[6] for r in graded) / max(len(graded), 1)
    linted = [r for r in rows if r[8]]
    for r in rows:
        if not r[6] or r[8]:
            print(f"- {r[1]} [{r[2]}] {r[5]}{' lints: ' + ','.join(r[8]) if r[8] else ''}: {r[4]}\n    {(r[7] or '')[:400]}")
    msg = f"Genie eval {run_id}: held-out and regression pass rate {rate:.3f} ({sum(r[6] for r in graded)} of {len(graded)}); lint failures {len(linted)}"
    print(msg)
    if rate < float(P["genie_min_pass_rate"]) or linted:
        raise Exception(msg + f"; minimum pass rate {P['genie_min_pass_rate']}, lint failures allowed 0")
    dbutils.notebook.exit(msg)


# COMMAND ----------

if P["mode"] == "generate":
    generate()
else:
    evaluate()
