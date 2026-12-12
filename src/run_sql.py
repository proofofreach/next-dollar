# Databricks notebook source
# MAGIC %md
# MAGIC Runs the project's SQL files for one stage on any Spark compute, replacing each `{{name}}` placeholder with the widget's value as a SQL string literal (as a SQL file task does).
# MAGIC The build job runs the same files as SQL file tasks on the warehouse; the verify job runs the `test` stage here, because the notebook prints every test's pass message.
# MAGIC Stages: `demo` (synthetic sample), `criteo` (case study; needs the raw file in the `raw` volume), `custom` (nothing to load; checks that your input tables exist), `core` (campaign map, readiness gate, model, metric view, planning functions, brief, scenarios, curve fit; on demo also truth scoring), `smoke` (fast install check), `test` (full suite, run by the verify job), `ai_all` (mapping proposals, channel tags and setup drafts; run by the setup job), `verify_ai` (the build snapshots of the AI isolation proof, then `ai_all`; run by the verify job).
# MAGIC Files with the prefix `ai:` call AI Functions. They run only when `enable_ai` is true, their input tables exist and a probe call to the endpoint succeeds. Otherwise the runner prints `AI skipped (...)`, logs a row in `ai_run_log` and goes on. AI output is a proposal: it goes to its own table and changes no plan.
# MAGIC Each statement's run time is printed and returned in the exit log.

# COMMAND ----------

import os
import re
import time

WIDGETS = {
    "catalog": "workspace", "schema": "next_dollar_demo", "stage": "core", "dataset": "demo", "primary_outcome": "value",
    "maturity_days": "45", "platform_label": "leads", "booked_label": "sales-accepted opportunities", "value_label": "pipeline value", "currency": "USD",
    "min_match_rate": "0.80", "min_date_coverage": "0.90", "min_period_days": "28", "tieout_tolerance": "0.02",
    "map_review_threshold": "0.60", "map_auto_approve_threshold": "", "enable_ai": "true",
    "llm_endpoint": "databricks-meta-llama-3-3-70b-instruct", "embedding_endpoint": "databricks-gte-large-en",
    "enable_vector_search": "false", "vector_search_endpoint": "next-dollar-vs",
    "channel_list": '["Paid Search","Paid Social","Display","Video","Email","Content Syndication","Review Sites","Webinars","Events","Affiliate","Other"]',
    "setup_source_schema": "", "setup_table_pattern": "%", "sample_defects": "mapping", "alert_pause_status": "PAUSED",
    "genie_min_pass_rate": "0.70",
}
for k, v in WIDGETS.items():
    dbutils.widgets.text(k, v)
PARAMS = {k: dbutils.widgets.get(k) for k in WIDGETS}
stage, dataset = PARAMS["stage"], PARAMS["dataset"]
CS = f"{PARAMS['catalog']}.{PARAMS['schema']}"
here = os.path.dirname(os.path.abspath("run_sql"))
# The Vector Search index name must be a constant in vector_search(); the runner derives it here.
PARAMS["vs_index"] = f"{CS}.map_source_index"

STAGES = {
    "demo": ["sample/generate_synthetic.sql"],
    "criteo": ["criteo/01_bronze.sql", "criteo/02_silver.sql", "criteo/03_to_contract.sql"],
    "custom": ["custom/check_inputs.sql"],  # bring your own input_* tables or views; see docs/input-contract.md
    "core": ["mapping/10_map.sql", "readiness/10_gate.sql", "core/20_gold.sql", "core/30_reconciliation.sql", "core/40_functions.sql", "core/45_brief.sql",
             "core/50_scenarios.sql", "core/60_response_fit.sql"]
            + (["sample/truth_scoring.sql"] if dataset == "demo" else []),  # the demo dashboard and Genie read truth_scores
    "smoke": ["tests/smoke.sql"],  # on demo, sample/truth_scoring.sql ends with the demo smoke test (SM9, SM12)
    "test": {"demo":   ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_mapping_demo.sql", "tests/test_ai_isolation.sql",
                        "tests/test_mapping_ai.sql", "tests/test_ai_outputs.sql", "tests/test_synthetic.sql", "tests/test_claims_demo.sql"],
             "criteo": ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_ai_isolation.sql",
                        "tests/test_ai_outputs.sql", "tests/test_claims_criteo.sql"],
             "custom": ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_ai_isolation.sql",
                        "tests/test_ai_outputs.sql"]}[dataset],
    "ai_all": ["mapping/20_propose_lexical.sql", "ai:mapping/21v_vector_candidates.sql", "ai:mapping/21_propose_ai.sql", "mapping/22_auto_approve.sql",
               "ai:tagging/10_channel_tags.sql", "ai:setup/10_draft_views.sql"],
}
# On demo, the views that only the setup agent and the tests read (raw_*, sample_mapping_truth) come first.
STAGES["ai_all"] = (["sample/raw_views.sql"] if dataset == "demo" else []) + STAGES["ai_all"]
# verify_ai: the build snapshots for the AI isolation tests, then the AI stage (run by the verify job).
STAGES["verify_ai"] = ["tests/00_snapshot.sql"] + STAGES["ai_all"]


def literal(v):
    return "'" + v.replace("\\", "\\\\").replace("'", "\\'") + "'"


def statements(path):
    """Split on lines that end with ';' (no statement in this project has an inner line ending in ';')."""
    text = open(path).read()
    for k, v in PARAMS.items():  # same rule as a SQL file task: each placeholder becomes a string literal
        text = text.replace("{{" + k + "}}", literal(v))
    buf = []
    for line in text.splitlines():
        if line.strip().startswith("--"):
            continue
        buf.append(line)
        if line.rstrip().endswith(";"):
            stmt = "\n".join(buf).strip().rstrip(";")
            buf = []
            if stmt:
                yield stmt
    rest = "\n".join(buf).strip()
    if rest:
        yield rest


def exists(table):
    return spark.catalog.tableExists(f"{CS}.{table}")


# --- AI guard (docs/ai-features.md) ------------------------------------------------------------------------------
AI_LOG_DDL = f"""create table if not exists {CS}.ai_run_log (
  run_at TIMESTAMP COMMENT 'When the stage ran or was skipped.',
  stage STRING COMMENT 'SQL file of the AI stage, without the ai: prefix.',
  status STRING COMMENT 'ok or skipped.',
  reason STRING COMMENT 'Why the stage was skipped; NULL when it ran.',
  model STRING COMMENT 'ai_similarity, ai_classify v2.1, or the llm_endpoint value.',
  rows_written BIGINT COMMENT 'Rows in the stage output table; NULL when skipped.'
) comment 'One row per AI stage run or skip. Audit trail; nothing reads it to change a number.'"""

CHANNEL_TAGS_DDL = f"""create table if not exists {CS}.channel_tags (
  campaign_id STRING, campaign_name STRING, current_channel STRING, proposed_channel STRING, confidence DOUBLE,
  error_message STRING, model STRING, tagged_at TIMESTAMP
) comment 'Proposed channel per campaign from its name. A helper for free-text names. Nothing reads this table; use it when you write your input_spend view.'"""

LLM = PARAMS["llm_endpoint"]
AI_FILES = {
    # file: (model label, output table, probe SQL, preconditions [(test, message)])
    "mapping/21v_vector_candidates.sql": (PARAMS["embedding_endpoint"] + " via vector_search", "campaign_map_candidates",
                                          f"select * from vector_search(index => {literal(PARAMS['vs_index'])}, query_text => 'a', num_results => 1)",
                                          [(lambda: exists("campaign_map_candidates"), "campaign_map_candidates not found"),
                                           (lambda: exists("map_source_texts"), "vector search index not found; run scripts/setup_vector_search.sh")]),
    "mapping/21_propose_ai.sql": ("ai_similarity", "campaign_map_proposals", "select ai_similarity('a', 'a')",
                                  [(lambda: exists("campaign_map_candidates"), "campaign_map_candidates not found")]),
    "tagging/10_channel_tags.sql": ("ai_classify v2.1", "channel_tags",
                                    """select ai_classify('search ad', '["Paid Search","Other"]', map('version', '2.1'))""",
                                    [(lambda: exists("input_spend"), "input_spend not found")]),
    "setup/10_draft_views.sql": (LLM, "setup_drafts",
                                 f"select ai_query({literal(LLM)}, 'Reply with OK', failOnError => false).errorMessage as err",
                                 [(lambda: PARAMS["setup_source_schema"].strip() != "", "setup_source_schema is empty")]),
}


def log_ai(f, status, reason, model, rows):
    spark.sql(f"insert into {CS}.ai_run_log values (current_timestamp(), :stage, :status, :reason, :model, :rows)",
              args={"stage": f, "status": status, "reason": reason, "model": model, "rows": rows})


def ai_ready(f):
    """Returns None when the AI file may run, else the skip message."""
    model, _, probe, pre = AI_FILES[f]
    if PARAMS["enable_ai"].strip().lower() != "true":
        return "enable_ai=false"
    for test, msg in pre:
        if not test():
            return msg
    try:
        rows = spark.sql(probe).collect()
        # ai_query with failOnError => false returns the error in a field instead of raising.
        if f == "setup/10_draft_views.sql" and rows and rows[0][0]:
            raise RuntimeError(rows[0][0])
    except Exception as e:  # an outage or a missing endpoint skips the stage; it never fails the task
        if f == "mapping/21v_vector_candidates.sql":
            return "vector search index not found; run scripts/setup_vector_search.sh (" + (str(e).strip().splitlines() or [""])[0][:200] + ")"
        return "endpoint unavailable: " + (str(e).strip().splitlines() or [""])[0][:300]
    return None


# --- Plan-only validation of setup drafts (7.4). Drafts are never run in any other way. ----------------------------
CONTRACT = {
    "input_spend": ["campaign_id", "channel", "date", "spend"],
    "input_platform_conversions": ["campaign_id", "date", "conversions", "value"],
    "input_booked_conversions": ["campaign_id", "date", "conversions", "value"],
    "campaign_map": ["crm_campaign_id", "source_campaign_id"],
}
UNSAFE = re.compile(r"(?i)\b(insert|update|delete|merge|create|drop|alter|truncate|grant|revoke|copy|call|use)\b")


def validate_drafts():
    drafts = spark.sql(f"""select draft_id, target_object, sql_text from {CS}.setup_drafts
                           where run_id = (select max_by(run_id, generated_at) from {CS}.setup_drafts)""").collect()
    out = []
    for d in drafts:
        text = (d.sql_text or "").strip()
        detail = None
        if not text:
            status = "empty"
        elif not re.match(r"(?i)^(select|with)\b", text) or ";" in text or UNSAFE.search(text):
            status, detail = "rejected_unsafe", "not a single SELECT, or it names a statement keyword"
        else:
            try:
                spark.sql("EXPLAIN " + text).collect()
                cols = [r[0].lower() for r in spark.sql("DESCRIBE QUERY " + text).collect()]
                status = "parses"
                missing = [c for c in CONTRACT.get(d.target_object, []) if c not in cols]
                if missing:
                    detail = "missing columns: " + ", ".join(missing)
            except Exception as e:
                status, detail = "parse_error", str(e)[:500]
        spark.sql(f"update {CS}.setup_drafts set validation_status = :s, validation_detail = :d where draft_id = :id",
                  args={"s": status, "d": detail, "id": d.draft_id})
        out.append(f"    setup draft {d.target_object}: {status}" + (f" ({detail[:200]})" if detail else ""))
    return out


# --- Run --------------------------------------------------------------------------------------------------------
log = []


def say(line):
    log.append(line)
    print(line)


def run_file(f):
    for stmt in statements(os.path.join(here, f)):
        first = next(l for l in stmt.splitlines() if l.strip())
        t0 = time.time()
        out = spark.sql(stmt)
        rows = out.collect() if f.startswith(("tests/", "custom/", "mapping/", "readiness/")) else []
        say(f"{time.time() - t0:7.1f}s [{f}] {first[:100]}")
        for row in rows:
            say(f"    {row[0]}")


NEWEST_RUN_INVALID = f"""select count_if(notes like 'The model output is not valid JSON%') = count(*) from {CS}.setup_drafts
                         where run_id = (select max_by(run_id, generated_at) from {CS}.setup_drafts)"""

t_stage = time.time()
files = STAGES[stage]
if stage in ("ai_all", "verify_ai"):
    spark.sql(AI_LOG_DDL)  # on custom the setup job can run before the first build
    # Empty output tables, so the tests can read them when a stage is skipped. No AI call.
    for stmt in list(statements(os.path.join(here, "setup/10_draft_views.sql")))[:2]:  # use ...; create table if not exists setup_drafts
        spark.sql(stmt)
    spark.sql(CHANNEL_TAGS_DDL)
    why = ("input tables not found; create them and run the build first" if not exists("input_booked_conversions")
           else "campaign_map_effective not found; run the build first" if not exists("campaign_map_effective") else None)
    if why:
        say(f"mapping proposals skipped: {why}")
        log_ai("mapping/21_propose_ai.sql", "skipped", f"mapping proposals skipped: {why}", "ai_similarity", None)
        files = [f for f in files if "mapping/" not in f]
    if PARAMS["enable_vector_search"].strip().lower() != "true":  # optional and off by default: no skip line, no log row
        files = [f for f in files if f != "ai:mapping/21v_vector_candidates.sql"]
for f in files:
    is_ai = f.startswith("ai:")
    f = f[3:] if is_ai else f
    if is_ai:
        why = ai_ready(f)
        if why:
            say(f"AI skipped ({f}): {why}")
            log_ai(f, "skipped", why, AI_FILES[f][0], None)
            continue
    run_file(f)
    if f == "setup/10_draft_views.sql" and spark.sql(NEWEST_RUN_INVALID).collect()[0][0]:
        # The model sometimes loops until max_tokens and returns cut-off JSON. Retry once; both runs stay in the append-only table.
        say("    setup agent: the model output was not valid JSON; retrying once")
        run_file(f)
    if is_ai:
        n = (spark.sql(f"select count(*) from {CS}.setup_drafts where run_id = (select max_by(run_id, generated_at) from {CS}.setup_drafts)").collect()[0][0]
             if f == "setup/10_draft_views.sql" else spark.table(f"{CS}.{AI_FILES[f][1]}").count())  # setup_drafts is append-only: this run's rows
        log_ai(f, "ok", None, AI_FILES[f][0], n)
        say(f"    AI ok ({f}): {n} rows in {AI_FILES[f][1]}")
        if f == "setup/10_draft_views.sql":
            for line in validate_drafts():
                say(line)
say(f"stage {stage} done in {time.time() - t_stage:.1f}s")
dbutils.notebook.exit("\n".join(log))
