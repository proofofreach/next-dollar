# Databricks notebook source
# MAGIC %md
# MAGIC Runs the project's SQL files for one stage on any Spark compute, replacing each `{{name}}` placeholder with the widget's value as a SQL string literal (as a SQL file task does).
# MAGIC The build job runs the same files as SQL file tasks on the warehouse; the verify job runs the `test` stage here, because the notebook prints every test's pass message.
# MAGIC Stages: `demo` (synthetic sample), `criteo` (case study; needs the raw file in the `raw` volume), `custom` (nothing to load; checks that your input tables exist), `core` (model, metric view, planning functions, brief, scenarios, curve fit; on demo also truth scoring), `smoke` (fast install check), `test` (full suite, run by the verify job).
# MAGIC Each statement's run time is printed and returned in the exit log.

# COMMAND ----------

import os
import time

dbutils.widgets.text("catalog", "workspace")
dbutils.widgets.text("schema", "next_dollar_demo")
dbutils.widgets.text("stage", "core")
dbutils.widgets.text("dataset", "demo")
dbutils.widgets.text("primary_outcome", "value")
dbutils.widgets.text("maturity_days", "45")
dbutils.widgets.text("platform_label", "leads")
dbutils.widgets.text("booked_label", "sales-accepted opportunities")
dbutils.widgets.text("value_label", "pipeline dollars")
PARAMS = {k: dbutils.widgets.get(k) for k in ("catalog", "schema", "stage", "dataset", "primary_outcome", "maturity_days",
                                            "platform_label", "booked_label", "value_label")}
stage, dataset = PARAMS["stage"], PARAMS["dataset"]

STAGES = {
    "demo": ["sample/generate_synthetic.sql"],
    "criteo": ["criteo/01_bronze.sql", "criteo/02_silver.sql", "criteo/03_to_contract.sql"],
    "custom": ["custom/check_inputs.sql"],  # bring your own input_* tables or views; see docs/input-contract.md
    "core": ["core/20_gold.sql", "core/30_reconciliation.sql", "core/40_functions.sql", "core/45_brief.sql", "core/50_scenarios.sql", "core/60_response_fit.sql"]
            + (["sample/truth_scoring.sql"] if dataset == "demo" else []),  # the demo dashboard and Genie read truth_scores
    "smoke": ["tests/smoke.sql"] + (["tests/smoke_demo.sql"] if dataset == "demo" else []),
    "test": {"demo":   ["tests/test_core.sql", "tests/test_synthetic.sql", "tests/test_claims_demo.sql"],
             "criteo": ["tests/test_core.sql", "tests/test_claims_criteo.sql"],
             "custom": ["tests/test_core.sql"]}[dataset],
}


def statements(path):
    """Split on lines that end with ';' (no statement in this project has an inner line ending in ';')."""
    text = open(path).read()
    for k, v in PARAMS.items():  # same rule as a SQL file task: each placeholder becomes a string literal
        text = text.replace("{{" + k + "}}", "'" + v.replace("\\", "\\\\").replace("'", "\\'") + "'")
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


here = os.path.dirname(os.path.abspath("run_sql"))
log = []
t_stage = time.time()
for f in STAGES[stage]:
    for stmt in statements(os.path.join(here, f)):
        first = next(l for l in stmt.splitlines() if l.strip())
        t0 = time.time()
        out = spark.sql(stmt)
        rows = out.collect() if f.startswith(("tests/", "custom/")) else []
        log.append(f"{time.time() - t0:7.1f}s [{f}] {first[:100]}")
        print(log[-1])
        for row in rows:
            log.append(f"    {row[0]}")
            print(log[-1])
log.append(f"stage {stage} done in {time.time() - t_stage:.1f}s")
print(log[-1])
dbutils.notebook.exit("\n".join(log))
