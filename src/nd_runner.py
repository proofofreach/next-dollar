"""Runs the project's SQL files for one stage on any Spark compute.

Each `{{name}}` placeholder becomes the parameter's value as a SQL string literal, as in a SQL file task. The build job
runs the same files as SQL file tasks on the warehouse. src/run_sql.py (the job notebook) and 02_company_setup.py (the
Company setup notebook) import this module. Do not use dbutils.notebook.run: it hangs on serverless.

Files with the prefix `ai:` call AI Functions. They run only when `enable_ai` is true, their input tables exist and a
probe call to the endpoint succeeds. Otherwise the runner logs `AI skipped (...)`, writes a row in `ai_run_log` and goes
on. AI output is a proposal: it goes to its own table and changes no plan.
"""
import os
import re
import time

HERE = os.path.dirname(os.path.abspath(__file__))

DEFAULTS = {
    "catalog": "workspace", "schema": "next_dollar_demo", "dataset": "demo", "primary_outcome": "value",
    "maturity_days": "45", "platform_label": "leads", "booked_label": "sales-accepted opportunities", "value_label": "pipeline value", "currency": "USD",
    "min_match_rate": "0.80", "min_date_coverage": "0.90", "min_period_days": "28", "tieout_tolerance": "0.02",
    "map_review_threshold": "0.60", "map_auto_approve_threshold": "", "enable_ai": "true",
    "llm_endpoint": "databricks-meta-llama-3-3-70b-instruct", "embedding_endpoint": "databricks-gte-large-en",
    "enable_vector_search": "false", "vector_search_endpoint": "next-dollar-vs",
    "channel_list": '["Paid Search","Paid Social","Display","Video","Email","Content Syndication","Review Sites","Webinars","Events","Affiliate","Other"]',
    "setup_source_schema": "", "setup_table_pattern": "%", "sample_defects": "mapping", "alert_pause_status": "PAUSED",
    "genie_min_pass_rate": "0.70",
    # Plan acceptance (src/loop/15_accept.sql, step 6 of the Company setup notebook). Not job parameters.
    "plan_id": "", "plan_extra_pct": "0", "plan_holdout": "0.5", "plan_effective_from": "", "decided_by": "", "plan_note": "",
    "eval_days": "28",
}


def stages(dataset):
    """Stage name -> list of SQL files (relative to src/). `ai:` marks a file that calls AI Functions."""
    core = (["mapping/10_map.sql", "readiness/10_gate.sql", "core/20_gold.sql", "core/30_reconciliation.sql", "core/40_functions.sql",
             "loop/10_loop.sql", "core/45_brief.sql", "core/50_scenarios.sql", "core/60_response_fit.sql"]
            + (["sample/truth_scoring.sql"] if dataset == "demo" else []))  # the demo dashboard and Genie read truth_scores
    ai_all = ((["sample/raw_views.sql"] if dataset == "demo" else [])  # views that only the setup agent and the tests read
              + ["mapping/20_propose_lexical.sql", "ai:mapping/21v_vector_candidates.sql", "ai:mapping/21_propose_ai.sql",
                 "mapping/22_auto_approve.sql", "ai:tagging/10_channel_tags.sql", "ai:setup/10_draft_views.sql"])
    s = {
        "demo": ["sample/generate_synthetic.sql"],
        "criteo": ["criteo/01_bronze.sql", "criteo/02_silver.sql", "criteo/03_to_contract.sql"],
        "custom": ["custom/check_inputs.sql"],  # bring your own input_* tables or views; see docs/input-contract.md
        "core": core,
        # on demo, sample/truth_scoring.sql ends with the demo smoke test (SM9, SM12)
        "smoke": ["tests/smoke.sql"],
        "test": {"demo":   ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_mapping_demo.sql",
                            "tests/test_ai_isolation.sql", "tests/test_mapping_ai.sql", "tests/test_ai_outputs.sql", "tests/test_synthetic.sql",
                            "tests/test_loop.sql", "tests/test_loop_sim.sql", "tests/test_claims_demo.sql"],
                 "criteo": ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_ai_isolation.sql",
                            "tests/test_ai_outputs.sql", "tests/test_loop.sql", "tests/test_claims_criteo.sql"],
                 "custom": ["tests/test_core.sql", "tests/test_readiness.sql", "tests/test_mapping.sql", "tests/test_ai_isolation.sql",
                            "tests/test_ai_outputs.sql", "tests/test_loop.sql"]}.get(dataset, []),
        "ai_all": ai_all,
        # the build snapshots for the AI isolation tests, then the AI stage (run by the verify job)
        "verify_ai": ["tests/00_snapshot.sql"] + ai_all,
        # Company setup notebook: the gate alone, the mapping proposals without channel tags or the setup agent, the build.
        "gate": ["mapping/10_map.sql", "readiness/10_gate.sql"],
        "propose": ["mapping/20_propose_lexical.sql", "ai:mapping/21_propose_ai.sql", "mapping/22_auto_approve.sql"],
        "stage": ["loop/14_stage.sql"],
        "accept": ["loop/14_stage.sql", "loop/15_accept.sql", "loop/10_loop.sql"],  # 10_loop rebuilds plan_readout_lines
        "cancel": ["loop/16_cancel.sql", "loop/10_loop.sql"],
    }
    s["build"] = s["core"] + s["smoke"]
    return s


AI_STAGES = ("ai_all", "verify_ai", "propose")


def literal(v):
    return "'" + str(v).replace("\\", "\\\\").replace("'", "\\'") + "'"


def statements(path, params):
    """Split on lines that end with ';' (no statement in this project has an inner line ending in ';'). Lines that start
    with -- are dropped. Each {{name}} placeholder becomes a SQL string literal."""
    text = open(path).read()
    for k, v in params.items():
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


# Plan-only validation of setup drafts. Drafts are never run in any other way.
CONTRACT = {
    "input_spend": ["campaign_id", "channel", "date", "spend"],
    "input_platform_conversions": ["campaign_id", "date", "conversions", "value"],
    "input_booked_conversions": ["campaign_id", "date", "conversions", "value"],
    "campaign_map": ["crm_campaign_id", "source_campaign_id"],
}
UNSAFE = re.compile(r"(?i)\b(insert|update|delete|merge|create|drop|alter|truncate|grant|revoke|copy|call|use)\b")


class Runner:
    def __init__(self, spark, params, say=print, src=HERE):
        self.spark = spark
        self.P = dict(DEFAULTS)
        self.P.update({k: v for k, v in params.items() if v is not None})
        self.CS = f"{self.P['catalog']}.{self.P['schema']}"
        # The Vector Search index name must be a constant in vector_search(); the runner derives it here.
        self.P["vs_index"] = f"{self.CS}.map_source_index"
        self.src = src
        self.log = []
        self._say = say
        llm = self.P["llm_endpoint"]
        ex = self.exists
        self.ai_files = {
            # file: (model label, output table, probe SQL, preconditions [(test, message)])
            "mapping/21v_vector_candidates.sql": (self.P["embedding_endpoint"] + " via vector_search", "campaign_map_candidates",
                                                  f"select * from vector_search(index => {literal(self.P['vs_index'])}, query_text => 'a', num_results => 1)",
                                                  [(lambda: ex("campaign_map_candidates"), "campaign_map_candidates not found"),
                                                   (lambda: ex("map_source_texts"), "vector search index not found; run scripts/setup_vector_search.sh")]),
            "mapping/21_propose_ai.sql": ("ai_similarity", "campaign_map_proposals", "select ai_similarity('a', 'a')",
                                          [(lambda: ex("campaign_map_candidates"), "campaign_map_candidates not found")]),
            "tagging/10_channel_tags.sql": ("ai_classify v2.1", "channel_tags",
                                            """select ai_classify('search ad', '["Paid Search","Other"]', map('version', '2.1'))""",
                                            [(lambda: ex("input_spend"), "input_spend not found")]),
            "setup/10_draft_views.sql": (llm, "setup_drafts",
                                         f"select ai_query({literal(llm)}, 'Reply with OK', failOnError => false).errorMessage as err",
                                         [(lambda: self.P["setup_source_schema"].strip() != "", "setup_source_schema is empty")]),
        }

    def say(self, line):
        self.log.append(line)
        self._say(line)

    def exists(self, table):
        return self.spark.catalog.tableExists(f"{self.CS}.{table}")

    def sql(self, text, args=None):
        return self.spark.sql(text, args=args) if args else self.spark.sql(text)

    # --- AI guard (docs/ai-features.md) ------------------------------------------------------------------------
    def ai_log_ddl(self):
        return f"""create table if not exists {self.CS}.ai_run_log (
  run_at TIMESTAMP COMMENT 'When the stage ran or was skipped.',
  stage STRING COMMENT 'SQL file of the AI stage, without the ai: prefix.',
  status STRING COMMENT 'ok, skipped or failed.',
  reason STRING COMMENT 'Why the stage was skipped or failed. NULL on success.',
  model STRING COMMENT 'ai_similarity, ai_classify v2.1, or the llm_endpoint value.',
  rows_written BIGINT COMMENT 'Rows in the stage output table; NULL when skipped.'
) comment 'One row per AI stage run or skip. Audit trail; nothing reads it to change a number.'"""

    def channel_tags_ddl(self):
        return f"""create table if not exists {self.CS}.channel_tags (
  campaign_id STRING, campaign_name STRING, current_channel STRING, proposed_channel STRING, confidence DOUBLE,
  error_message STRING, model STRING, tagged_at TIMESTAMP
) comment 'Proposed channel per campaign from its name. A helper for free-text names. Nothing reads this table; use it when you write your input_spend view.'"""

    def log_ai(self, f, status, reason, model, rows):
        self.sql(f"insert into {self.CS}.ai_run_log values (current_timestamp(), :stage, :status, :reason, :model, :rows)",
                 {"stage": f, "status": status, "reason": reason, "model": model, "rows": rows})

    def ai_ready(self, f):
        """Returns None when the AI file may run, else the skip message."""
        _, _, probe, pre = self.ai_files[f]
        if self.P["enable_ai"].strip().lower() != "true":
            return "enable_ai=false"
        for test, msg in pre:
            if not test():
                return msg
        try:
            rows = self.sql(probe).collect()
            # ai_query with failOnError => false returns the error in a field instead of raising.
            if f == "setup/10_draft_views.sql" and rows and rows[0][0]:
                raise RuntimeError(rows[0][0])
        except Exception as e:  # an outage or a missing endpoint skips the stage; it never fails the task
            first = (str(e).strip().splitlines() or [""])[0]
            if f == "mapping/21v_vector_candidates.sql":
                return "vector search index not found; run scripts/setup_vector_search.sh (" + first[:200] + ")"
            return "endpoint unavailable: " + first[:300]
        return None

    def validate_drafts(self):
        CS = self.CS
        drafts = self.sql(f"""select draft_id, target_object, sql_text from {CS}.setup_drafts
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
                    self.sql("EXPLAIN " + text).collect()
                    cols = [r[0].lower() for r in self.sql("DESCRIBE QUERY " + text).collect()]
                    status = "parses"
                    missing = [c for c in CONTRACT.get(d.target_object, []) if c not in cols]
                    if missing:
                        detail = "missing columns: " + ", ".join(missing)
                except Exception as e:
                    status, detail = "parse_error", str(e)[:500]
            self.sql(f"update {CS}.setup_drafts set validation_status = :s, validation_detail = :d where draft_id = :id",
                     {"s": status, "d": detail, "id": d.draft_id})
            out.append(f"    setup draft {d.target_object}: {status}" + (f" ({detail[:200]})" if detail else ""))
        return out

    # --- Run ----------------------------------------------------------------------------------------------------
    def run_file(self, f, *, inputs_only=False):
        """Runs every statement of one file. Returns the rows of the last statement that returned rows."""
        last = []
        params = dict(self.P, setup_inputs_only="yes" if inputs_only else "no")
        for stmt in statements(os.path.join(self.src, f), params):
            first = next(l for l in stmt.splitlines() if l.strip())
            t0 = time.time()
            out = self.sql(stmt)
            rows = out.collect() if f.startswith(("tests/", "custom/", "mapping/", "readiness/", "loop/")) else []
            self.say(f"{time.time() - t0:7.1f}s [{f}] {first[:100]}")
            for row in rows:
                if len(row):
                    self.say(f"    {row[0]}")
            last = rows or last
        return last

    def newest_run_invalid(self):
        return self.sql(f"""select count_if(notes like 'The model output is not valid JSON%') = count(*) from {self.CS}.setup_drafts
                            where run_id = (select max_by(run_id, generated_at) from {self.CS}.setup_drafts)""").collect()[0][0]

    def run_stage(self, stage):
        t_stage = time.time()
        files = list(stages(self.P["dataset"])[stage])
        if stage in AI_STAGES:
            self.sql(self.ai_log_ddl())  # on custom the setup job can run before the first build
            # Empty output tables, so the tests can read them when a stage is skipped. No AI call.
            for stmt in list(statements(os.path.join(self.src, "setup/10_draft_views.sql"), self.P))[:2]:
                self.sql(stmt)  # use ...; create table if not exists setup_drafts
            self.sql(self.channel_tags_ddl())
            why = ("input tables not found; create them and run the build first" if not self.exists("input_booked_conversions")
                   else "campaign_map_effective not found; run the build first" if not self.exists("campaign_map_effective") else None)
            if why:
                self.say(f"mapping proposals skipped: {why}")
                self.log_ai("mapping/21_propose_ai.sql", "skipped", f"mapping proposals skipped: {why}", "ai_similarity", None)
                files = [f for f in files if "mapping/" not in f]
            if self.P["enable_vector_search"].strip().lower() != "true":  # optional and off by default: no skip line, no log row
                files = [f for f in files if f != "ai:mapping/21v_vector_candidates.sql"]
        for f in files:
            if f == "tests/test_loop_sim.sql" and not self.exists("sim_reader_summary"):
                self.say("S1, S2 skipped: sim_reader_summary not found (run scripts/test_loop.sh, then next_dollar_simulate)")
                continue
            is_ai = f.startswith("ai:")
            f = f[3:] if is_ai else f
            if is_ai:
                why = self.ai_ready(f)
                if why:
                    self.say(f"AI skipped ({f}): {why}")
                    self.log_ai(f, "skipped", why, self.ai_files[f][0], None)
                    continue
            self.run_file(f)
            if f == "setup/10_draft_views.sql" and self.newest_run_invalid():
                # A looping optional join can truncate all three input drafts.
                # Omit that field on the one permitted retry and preserve both attempts.
                self.say("    setup agent: invalid JSON, retrying once with only the three inputs")
                self.run_file(f, inputs_only=True)
                if self.newest_run_invalid():
                    reason = "Invalid setup JSON after the input-only retry. Review setup_drafts."
                    self.log_ai(f, "failed", reason, self.ai_files[f][0], 4)
                    raise RuntimeError(reason)
            if is_ai:
                CS = self.CS
                n = (self.sql(f"select count(*) from {CS}.setup_drafts where run_id = (select max_by(run_id, generated_at) from {CS}.setup_drafts)").collect()[0][0]
                     if f == "setup/10_draft_views.sql" else self.spark.table(f"{CS}.{self.ai_files[f][1]}").count())  # setup_drafts is append-only
                self.log_ai(f, "ok", None, self.ai_files[f][0], n)
                self.say(f"    AI ok ({f}): {n} rows in {self.ai_files[f][1]}")
                if f == "setup/10_draft_views.sql":
                    for line in self.validate_drafts():
                        self.say(line)
        self.say(f"stage {stage} done in {time.time() - t_stage:.1f}s")
        return self.log


# --- Company setup notebook helpers (02_company_setup.py) ---------------------------------------------------------------
# Column rules of the input contract (docs/input-contract.md). For each view column: name patterns in order of
# preference (regular expressions on the lower-case column name) and the allowed type families.
VIEW_RULES = {
    "input_spend": [("campaign_id", [r"^campaign_id$", r"campaign_?id", r"^id$"], "any"),
                    ("channel", [r"^channel$", r"channel", r"network", r"platform", r"source"], "string"),
                    ("date", [r"^date$", r"segments_date", r"_date$", r"^day$", r"date"], "date"),
                    ("spend", [r"^spend$", r"cost_micros", r"spend_micros", r"^cost$", r"spend", r"cost", r"amount_spent"], "number")],
    "input_platform_conversions": [("campaign_id", [r"^campaign_id$", r"campaign_?id", r"^id$"], "any"),
                                   ("date", [r"^date$", r"segments_date", r"_date$", r"^day$", r"date"], "date"),
                                   ("conversions", [r"^conversions$", r"metrics_conversions$", r"conversions$", r"leads", r"conversion"], "number"),
                                   ("value", [r"conversions_value", r"conversion_value", r"^value$"], "number?")],
    "input_booked_conversions": [("campaign_id", [r"^campaign_id$", r"campaign_?id", r"^id$"], "any"),
                                 ("date", [r"^date$", r"created_date", r"_date$", r"^day$", r"date"], "date"),
                                 ("conversions", [r"^conversions$", r"_count$", r"count", r"conversions", r"opportunit", r"deals", r"orders"], "number"),
                                 ("value", [r"^value$", r"amount", r"revenue", r"pipeline", r"value"], "number?")],
    "input_source_campaigns": [("campaign_id", [r"^campaign_id$", r"campaign_?id", r"^id$"], "any"),
                               ("campaign_name", [r"^campaign_name$", r"campaign_name", r"^name$", r"name"], "string"),
                               ("channel", [r"^channel$", r"channel", r"network", r"platform"], "string?"),
                               ("status", [r"^status$", r"status", r"state"], "string?"),
                               ("utm_campaign", [r"utm_campaign", r"utm"], "string?")],
    "input_crm_campaigns": [("crm_campaign_id", [r"^crm_campaign_id$", r"campaign_?id", r"^id$"], "any"),
                            ("crm_campaign_name", [r"crm_campaign_name", r"campaign_name", r"^name$", r"name"], "string"),
                            ("campaign_type", [r"campaign_type", r"^type$", r"type"], "string?"),
                            ("utm_campaign", [r"utm_campaign", r"utm"], "string?")],
}
VIEW_TABLE_WIDGET = {"input_spend": "spend_table", "input_platform_conversions": "platform_table",
                     "input_booked_conversions": "booked_table", "input_source_campaigns": "ad_campaigns_table",
                     "input_crm_campaigns": "crm_campaigns_table"}
FILL_IN = "<fill in>"


def _family(t):
    t = t.lower()
    if t.startswith(("string", "varchar", "char")):
        return "string"
    if t.startswith(("date", "timestamp")):
        return "date"
    if t.startswith(("double", "float", "int", "bigint", "smallint", "tinyint", "decimal", "long")):
        return "number"
    return "other"


def view_statement(view, source, columns):
    """Matches the source table's columns to the contract by name and type. columns: [(name, type)].
    Returns (sql, unmatched view columns). An optional column with no match becomes NULL; a required one <fill in>."""
    used, sel, missing = set(), [], []
    for col, patterns, kind in VIEW_RULES[view]:
        optional = kind.endswith("?")
        fam = kind.rstrip("?")
        pick = None
        for p in patterns:
            for name, typ in columns:
                if name in used or not re.search(p, name.lower()):
                    continue
                f = _family(typ)
                if fam == "any" or f == fam or (fam == "date" and f == "date") or (fam == "number" and f == "number"):
                    pick = (name, typ)
                    break
            if pick:
                break
        if pick is None:
            if optional:
                sel.append(f"cast(null as {'double' if fam == 'number' else 'string'}) as {col}")
            else:
                sel.append(f"{FILL_IN} as {col}")
                missing.append(col)
            continue
        used.add(pick[0])
        name, typ = pick
        expr = f"`{name}`"
        if col.endswith("campaign_id"):
            expr = f"cast({expr} as string)"
        elif fam == "date":
            expr = f"to_date({expr})"
        elif fam == "number":
            expr = f"cast({expr} as double) / 1e6" if "micros" in name.lower() else f"cast({expr} as double)"
        sel.append(f"{expr} as {col}")
    distinct = "distinct " if view in ("input_source_campaigns", "input_crm_campaigns") else ""
    return (f"create or replace view {{target}}.{view}\ncomment 'Input contract view made by the Company setup notebook from {source}.'\nas select {distinct}"
            + ",\n       ".join(sel) + f"\nfrom {source}"), missing


CHOICES_SQL = """
create or replace table {CS}.mapping_review_choices
comment 'Choices for step 4 of the Company setup notebook: up to three candidates per unmatched CRM campaign (the 300 largest by booked share). Proposals only; nothing here changes a number.'
as
with q as (
  select campaign_id as crm_campaign_id, share_of_side, size_rank
  from {CS}.unmatched_campaigns where side = 'booked_no_spend' and size_rank <= 300
),
crm as (select crm_campaign_id, max(crm_campaign_name) as crm_name from {CS}.input_crm_campaigns group by all),
src as (select campaign_id, max(campaign_name) as source_name from {CS}.input_source_campaigns group by all),
p as (select * from {CS}.campaign_map_proposals where rank <= 3)
select q.crm_campaign_id, q.size_rank, q.share_of_side, p.source_campaign_id, p.confidence, p.rank, coalesce(p.suggested, false) as suggested, p.method,
       regexp_replace(concat('#', q.size_rank, ' | ', coalesce(crm.crm_name, q.crm_campaign_id), ' -> ',
                             coalesce(src.source_name, p.source_campaign_id), ' | ', format_number(p.confidence, 2), ' | ',
                             format_number(100 * q.share_of_side, 1), '% of booked'), ',', ';') as choice,
       regexp_replace(concat('#', q.size_rank, ' | ', coalesce(crm.crm_name, q.crm_campaign_id), ' | ',
                             format_number(100 * q.share_of_side, 1), '% of booked'), ',', ';') as campaign_choice
from q
left join p using (crm_campaign_id)
left join crm using (crm_campaign_id)
left join src on src.campaign_id = p.source_campaign_id
"""


def parse_ticks(value):
    return [v.strip() for v in (value or "").split(",") if v.strip() and v.strip() != "(none)"]


def apply_mapping(spark, CS, approve, not_paid):
    """Inserts the ticked choices into campaign_map with current_user(). Returns (n_links, n_not_paid) or raises
    ValueError with a message for the user. Rows that are already in campaign_map are not inserted again."""
    rows = spark.sql(f"select * from {CS}.mapping_review_choices").collect()
    by_choice = {r.choice: r for r in rows if r.source_campaign_id is not None}
    by_campaign = {r.campaign_choice: r.crm_campaign_id for r in rows}
    ids = {r.crm_campaign_id for r in rows}
    picks, unknown = {}, []
    for t in approve:
        if t == "(all suggested)":
            for r in rows:
                if r.suggested and r.source_campaign_id is not None:
                    picks.setdefault(r.crm_campaign_id, []).append((r.source_campaign_id, r.method, r.confidence, "(all suggested)"))
        elif t in by_choice:
            r = by_choice[t]
            picks.setdefault(r.crm_campaign_id, []).append((r.source_campaign_id, r.method, r.confidence, "ticked"))
        else:
            unknown.append(t)
    links = {}
    for crm, opts in picks.items():
        srcs = {o[0] for o in opts}
        if len(srcs) > 1:
            raise ValueError(f"Two ticks for one CRM campaign ({crm}): {', '.join(sorted(srcs))}. Tick one, then run this cell again.")
        links[crm] = opts[0]
    np_ids = []
    for t in not_paid:
        crm = by_campaign.get(t, t if t in ids else None)
        if crm is None:
            unknown.append(t)
        elif crm in links:
            raise ValueError(f"CRM campaign {crm} is both ticked for a link and marked not paid. Choose one.")
        else:
            np_ids.append(crm)
    n_links = n_np = 0
    for crm, (src, method, conf, how) in links.items():
        n_links += spark.sql(f"""insert into {CS}.campaign_map
            select :crm, :src, :method, :conf, current_user(), current_timestamp(), :note
            where not exists (select 1 from {CS}.campaign_map where crm_campaign_id = :crm and source_campaign_id <=> :src)""",
            args={"crm": crm, "src": src, "method": method or "lexical", "conf": conf,
                  "note": f"Company setup notebook, step 4: {how}"}).collect()[0][0]
    for crm in np_ids:
        n_np += spark.sql(f"""insert into {CS}.campaign_map
            select :crm, cast(null as string), 'not_paid', cast(null as double), current_user(), current_timestamp(), 'Company setup notebook, step 4: not paid'
            where not exists (select 1 from {CS}.campaign_map where crm_campaign_id = :crm and source_campaign_id is null)""",
            args={"crm": crm}).collect()[0][0]
    return n_links, n_np, unknown


# Defaults of the custom target in databricks.yml, for the Company setup notebook outside a bundle deployment.
CUSTOM_DEFAULTS = {"schema": "next_dollar_custom", "dataset": "custom", "primary_outcome": "auto", "maturity_days": "auto",
                   "platform_label": "platform conversions", "booked_label": "booked conversions", "value_label": "booked value",
                   "currency": "USD", "setup_source_schema": "", "setup_table_pattern": "%"}

INSTALL_STATE_DDL = """create table if not exists {CS}.install_state (
  kind STRING COMMENT 'dashboard or genie.',
  id STRING COMMENT 'The object ID in the workspace.',
  url STRING COMMENT 'Link to the object.',
  created_at TIMESTAMP COMMENT 'When the notebook created it.',
  created_by STRING COMMENT 'current_user() of the person who ran the notebook.'
) comment 'The dashboard and the Genie agent that the Company setup notebook created outside a bundle deployment. A later run updates the same objects.'"""


def _scripts():
    path = os.path.join(HERE, "..", "scripts")
    if path not in __import__("sys").path:
        __import__("sys").path.insert(0, path)
    import build_dashboard
    import build_genie
    return build_dashboard, build_genie


def definitions(spark, CS, p):
    """The dashboard and Genie definitions for this schema, from the same generators the bundle uses."""
    bd, bg = _scripts()
    catalog, schema = CS.split(".")
    rs = spark.sql(f"select primary_outcome, maturity_days from {CS}.run_settings").collect()[0]
    cur = p.get("currency") or "USD"
    bd.set_currency(cur)
    if p["dataset"] in bd.DATASETS:
        bd.DATASETS[p["dataset"]]["maturity_days"] = rs.maturity_days
    dash = bd.build(p["dataset"], rs.primary_outcome)
    for ds in dash["datasets"]:
        ds["catalog"], ds["schema"] = catalog, schema
    space = bg.build(catalog, schema, p["dataset"], cur)
    return dash, space


def publish(w, spark, CS, warehouse_id, p, target, in_bundle, parent=None):
    """Returns {name: url}. In a bundle deployment the bundle owns the dashboard and the Genie agent: only find them.
    Else create or update both, and record them in install_state."""
    import json
    host = w.config.host.rstrip("/")
    if in_bundle:
        out = {}
        for d in w.lakeview.list():
            if d.display_name == f"Where should the next dollar go? ({target})":
                out["Dashboard"] = f"{host}/dashboardsv3/{d.dashboard_id}/published"
        r = w.api_client.do("GET", "/api/2.0/genie/spaces")
        for s in r.get("spaces", []):
            if s.get("title") == f"Next dollar: budget questions ({target})":
                out["Genie agent"] = f"{host}/genie/rooms/{s['space_id']}"
        return out
    dash, space = definitions(spark, CS, p)
    spark.sql(INSTALL_STATE_DDL.format(CS=CS))
    state = {r.kind: r.id for r in spark.sql(f"select kind, max_by(id, created_at) as id from {CS}.install_state group by kind").collect()}
    parent = parent or f"/Users/{spark.sql('select current_user()').collect()[0][0]}"
    out = {}
    # Dashboard
    body = {"display_name": f"Where should the next dollar go? ({CS})", "serialized_dashboard": json.dumps(dash), "warehouse_id": warehouse_id}
    did = state.get("dashboard")
    try:
        if did:
            w.api_client.do("PATCH", f"/api/2.0/lakeview/dashboards/{did}", body=body)
        else:
            raise LookupError
    except Exception:
        did = w.api_client.do("POST", "/api/2.0/lakeview/dashboards", body=dict(body, parent_path=parent))["dashboard_id"]
        spark.sql(f"insert into {CS}.install_state values ('dashboard', :id, :url, current_timestamp(), current_user())",
                  args={"id": did, "url": f"{host}/dashboardsv3/{did}/published"})
    w.api_client.do("POST", f"/api/2.0/lakeview/dashboards/{did}/published", body={"warehouse_id": warehouse_id, "embed_credentials": True})
    out["Dashboard"] = f"{host}/dashboardsv3/{did}/published"
    # Genie agent
    body = {"title": f"Next dollar: budget questions ({CS})", "warehouse_id": warehouse_id, "serialized_space": json.dumps(space),
            "description": "Reconcile platform counts with your books and ask where the next dollar should go."}
    sid = state.get("genie")
    try:
        if sid:
            w.api_client.do("PATCH", f"/api/2.0/genie/spaces/{sid}", body=body)
        else:
            raise LookupError
    except Exception:
        sid = w.api_client.do("POST", "/api/2.0/genie/spaces", body=dict(body, parent_path=parent))["space_id"]
        spark.sql(f"insert into {CS}.install_state values ('genie', :id, :url, current_timestamp(), current_user())",
                  args={"id": sid, "url": f"{host}/genie/rooms/{sid}"})
    out["Genie agent"] = f"{host}/genie/rooms/{sid}"
    return out
