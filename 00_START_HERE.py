# Databricks notebook source
# MAGIC %md
# MAGIC # Start here · Which channel deserves your next dollar?
# MAGIC
# MAGIC **Select Run all.** Explore the sample below while we build your six-page **Budget review** dashboard. The first run takes a few minutes. Bookmark the dashboard for your next visit.
# MAGIC
# MAGIC **Already installed?** Open your published dashboard or <a href="$./01_budget_review">review an existing build</a>. To connect company data, send <a href="$./02_company_setup">Company setup</a> to your analyst.
# MAGIC
# MAGIC This sample uses notebook compute, a SQL warehouse and a separate Unity Catalog schema. It never connects to ad accounts, accepts a plan or schedules jobs.

# COMMAND ----------

import sys
from pathlib import Path

sys.path.insert(0, str(Path.cwd() / "src"))
from review.report import start_preview

# Show a saved example immediately, even if the workspace cannot create a schema or dashboard.
displayHTML(start_preview())

# COMMAND ----------

# MAGIC %md
# MAGIC ## Open your dashboard
# MAGIC The example above works on its own. The dashboard below runs SQL in your workspace.
# MAGIC If your administrator requires a particular catalog or warehouse, set its name here before running this cell.

# COMMAND ----------

import json
from html import escape

from databricks.sdk import WorkspaceClient

from sample_install import install

catalog = ""  # Blank selects workspace, then main.
warehouse = ""  # Blank prefers an available running serverless warehouse.
path = dbutils.notebook.entry_point.getDbutils().notebook().getContext().notebookPath().get()
try:
    result = install(WorkspaceClient(), spark, path, catalog, warehouse)
except Exception as exc:
    print("The saved sample above still works. Ask your analyst to check catalog access, "
          "the SQL warehouse and dashboard publishing permissions. Then rerun this cell.")
    print("Build detail:", str(exc).splitlines()[0][:400] if str(exc) else type(exc).__name__)
    raise
displayHTML(f"""
<div style="font:16px/1.55 Helvetica,Arial,sans-serif;color:#142f38;padding:12px">
  <a target="_blank" rel="noopener" href="{escape(result['url'])}"
     style="display:inline-block;background:#006955;color:white;padding:12px 18px;border-radius:5px">Open Budget review ↗</a>
  <p><b>Synthetic sample</b> · <code>{escape(result['schema'])}</code></p>
  <p>Start with <b>Budget review</b>. Compare the risk of a smaller move.
  In <b>Channels</b>, find the cheapest opportunity. Use <b>Campaign moves</b> to inspect the proposed changes.</p>
  <p>Look at <b>Data checks</b> before acting. <b>SQL evidence</b> reproduces the figures.
  <b>Test results</b> stays empty until a plan is recorded.</p>
</div>""")
print(result["url"])

# COMMAND ----------

# MAGIC %md
# MAGIC ## Ready to use your data?
# MAGIC Send <a href="$./02_company_setup">Company setup</a> to your analyst. Ask them to connect daily campaign spend, platform conversions and CRM outcomes in a separate schema. **Stop after step 5** and share the Budget review link. No plan approval is needed.

# COMMAND ----------

# Return the verification record only to a job. Keep the link as the last interactive result.
if dbutils.widgets.getAll().get("verify_sample") == "yes":
    dbutils.notebook.exit(json.dumps(result))
