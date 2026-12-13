# Databricks notebook source
# MAGIC %md
# MAGIC Runs the project's SQL files for one stage on any Spark compute (the jobs `next_dollar_setup` and `next_dollar_verify` use it). The logic is in the module `nd_runner.py` next to this notebook; the Company setup notebook imports the same module.
# MAGIC Stages: `demo` (synthetic sample), `criteo` (case study; needs the raw file in the `raw` volume), `custom` (nothing to load; checks that your input tables exist), `core` (campaign map, readiness gate, model, metric view, planning functions, brief, scenarios, curve fit; on demo also truth scoring), `smoke` (fast install check), `build` (`core`, then `smoke`), `gate` (campaign map and readiness gate), `propose` (mapping proposals, no channel tags, no setup agent), `test` (full suite, run by the verify job), `ai_all` (mapping proposals, channel tags and setup drafts; run by the setup job), `verify_ai` (the build snapshots of the AI isolation proof, then `ai_all`; run by the verify job).
# MAGIC Each `{{name}}` placeholder becomes the widget's value as a SQL string literal, as in a SQL file task. Each statement's run time is printed and returned in the exit log.

# COMMAND ----------

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath("run_sql")))
import nd_runner  # noqa: E402

for k, v in dict(nd_runner.DEFAULTS, stage="core").items():
    dbutils.widgets.text(k, v)
PARAMS = {k: dbutils.widgets.get(k) for k in nd_runner.DEFAULTS}
runner = nd_runner.Runner(spark, PARAMS)
log = runner.run_stage(dbutils.widgets.get("stage"))
dbutils.notebook.exit("\n".join(log))
