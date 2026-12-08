# Databricks notebook source
# MAGIC %md
# MAGIC Runs the project's SQL files for one stage, replacing `{{catalog}}` and `{{schema}}`.
# MAGIC Stages: `demo` (synthetic sample), `criteo` (case study; needs the raw file in the `raw` volume), `core` (model, metric view, optimizer, scenarios, curve fit), `test`.

# COMMAND ----------

import os

dbutils.widgets.text("catalog", "workspace")
dbutils.widgets.text("schema", "next_dollar_demo")
dbutils.widgets.text("stage", "core")
dbutils.widgets.text("dataset", "demo")
catalog, schema, stage, dataset = (dbutils.widgets.get(k) for k in ("catalog", "schema", "stage", "dataset"))

STAGES = {
    "demo": ["sample/generate_synthetic.sql"],
    "criteo": ["criteo/01_bronze.sql", "criteo/02_silver.sql", "criteo/03_to_contract.sql"],
    "custom": [],  # bring your own input_* tables or views; see docs/input-contract.md
    "core": ["core/20_gold.sql", "core/30_reconciliation.sql", "core/40_functions.sql", "core/50_scenarios.sql", "core/60_response_fit.sql"],
    "test": ["tests/test_synthetic.sql"] if dataset == "demo" else [],
}


def statements(path):
    """Split on lines that end with ';' (no statement in this project has an inner line ending in ';')."""
    text = open(path).read().replace("{{catalog}}", catalog).replace("{{schema}}", schema)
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
for f in STAGES[stage]:
    for stmt in statements(os.path.join(here, f)):
        first = next(l for l in stmt.splitlines() if l.strip())
        log.append(f"[{f}] {first[:100]}")
        print(log[-1])
        out = spark.sql(stmt)
        if f.startswith("tests/"):
            for row in out.collect():
                log.append(f"    {row[0]}")
                print(log[-1])
log.append(f"stage {stage} done")
dbutils.notebook.exit("\n".join(log))
