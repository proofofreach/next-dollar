# Databricks notebook source
# MAGIC %md
# MAGIC # Budget review
# MAGIC Run all after a successful build. This notebook only reads data. It compares three ways to redistribute the same budget.
# MAGIC For setup, mapping or plan acceptance, open <a href="$./02_company_setup">Company setup</a>.

# COMMAND ----------

import os
import sys

from databricks.sdk import WorkspaceClient

sys.path.insert(0, os.path.join(os.getcwd(), "src"))
from review.report import render, snapshot

path = dbutils.notebook.entry_point.getDbutils().notebook().getContext().notebookPath().get()
target = path.split("/.bundle/")[1].split("/")[1] if "/.bundle/" in path else None
params = {"catalog": "workspace", "schema": "next_dollar_custom"}
if target:
    client = WorkspaceClient()
    jobs = list(client.jobs.list(name=f"next-dollar build ({target})"))
    if len(jobs) != 1:
        raise ValueError("Cannot identify one build job. Check the target and job permissions.")
    params.update({p.name: p.default for p in client.jobs.get(jobs[0].job_id).settings.parameters})
dbutils.widgets.text("catalog", params["catalog"], "Catalog")
dbutils.widgets.text("schema", params["schema"], "Schema")

# COMMAND ----------

catalog, schema = [dbutils.widgets.get(key).strip() for key in ("catalog", "schema")]
namespace = ".".join("`" + x.replace("`", "``") + "`" for x in (catalog, schema))
spark.sql(f"use {namespace}")
if not all(spark.catalog.tableExists(t) for t in ("run_settings", "campaign_economics", "readiness_report", "rebalance_plan")):
    raise ValueError("No completed build in this schema. Check Catalog and Schema or finish step 5 in Company setup.")

installed = (catalog, schema) == (params["catalog"], params["schema"])
dataset = params.get("dataset") if installed else None
demo = (dataset == "demo") or (catalog, schema) == ("workspace", "next_dollar_demo")
criteo = (dataset == "criteo") or (catalog, schema) == ("workspace", "next_dollar")
label = "Synthetic B2B" if demo else "Criteo · 2017" if criteo else f"{catalog}.{schema}"
review = snapshot(lambda statement: spark.sql(statement).first()[0], label, demo)
displayHTML(render([review]))
