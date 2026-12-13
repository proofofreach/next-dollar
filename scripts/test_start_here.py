"""Run the sample notebook twice in a synced project folder. Keep the sample for inspection."""
import argparse
import json
from pathlib import Path
import subprocess
import time

import build_dashboard

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("folder", help="Workspace folder containing the synced 00_START_HERE notebook")
args = parser.parse_args()
out = Path("data/start-here-check")
out.mkdir(parents=True, exist_ok=True)


def cli(*cmd):
    return json.loads(subprocess.check_output(["databricks", *cmd, "-o", "json"]))


def run():
    body = {"run_name": "Next Dollar sample first run", "tasks": [
        {"task_key": "sample", "notebook_task": {
            "notebook_path": args.folder.rstrip("/") + "/00_START_HERE", "base_parameters": {"verify_sample": "yes"}}}]}
    rid = cli("jobs", "submit", "--no-wait", "--json", json.dumps(body))["run_id"]
    print(f"Run {rid}", flush=True)
    for _ in range(180):
        state = cli("jobs", "get-run", str(rid))
        if state["state"]["life_cycle_state"] in ("TERMINATED", "SKIPPED", "INTERNAL_ERROR"):
            break
        time.sleep(10)
    assert state["state"].get("result_state") == "SUCCESS", state["state"]
    task = cli("jobs", "get-run-output", str(state["tasks"][0]["run_id"]))
    return rid, json.loads(task["notebook_output"]["result"])


one, first = run()
assert first["schema"].split(".")[1].startswith("next_dollar_sample_")
two, second = run()
assert second["reused"] and first["dashboard_id"] == second["dashboard_id"] and first["schema"] == second["schema"]
dash = cli("lakeview", "get", first["dashboard_id"])
assert not cli("lakeview", "get-published", first["dashboard_id"])["embed_credentials"]
definition = json.loads(dash["serialized_dashboard"])
pages = [p["displayName"] for p in definition["pages"]]
assert pages == ["Budget review", "Channels", "Campaign moves", "Test results", "Data checks", "SQL evidence"]
catalog, schema = first["schema"].split(".")
# Only execute the known sample queries. A dashboard owner may have edited the draft since install.
build_dashboard.set_currency("USD")
expected = build_dashboard.build("demo", "value")["datasets"]


def queries(datasets):
    return {d["name"]: "".join(d["queryLines"]).strip() for d in datasets}


assert queries(definition["datasets"]) == queries(expected), "Sample dashboard SQL differs from this checkout."
counts = {}
for dataset in definition["datasets"]:
    assert (dataset["catalog"], dataset["schema"]) == (catalog, schema)
    sql = "".join(dataset["queryLines"])
    request = dict(statement=sql, catalog=catalog, schema=schema, warehouse_id=dash["warehouse_id"],
                   wait_timeout="50s", on_wait_timeout="CONTINUE")
    endpoint = "/api/2.0/sql/statements"
    result = cli("api", "post", endpoint, "--json", json.dumps(request))
    for _ in range(60):
        if result["status"]["state"] not in ("PENDING", "RUNNING"):
            break
        time.sleep(3)
        result = cli("api", "get", endpoint + "/" + result["statement_id"])
    assert result["status"]["state"] == "SUCCEEDED", (dataset["name"], result["status"])
    name = dataset["name"]
    rows = result["result"].get("data_array", [])
    counts[name] = len(rows)
    print(name, len(rows), flush=True)
    if name == "ds_channel":
        by_channel = {r[0]: r for r in rows}
        assert round(float(by_channel["Content Syndication"][2]), 2) == 58.52
        assert round(float(by_channel["Paid Search"][3]), 2) == 1337.69
    if name == "ds_loop_plans":
        assert "No plan" in rows[0][-1]
assert counts["ds_channel"] == 5 and counts["ds_moves"] == 78 and counts["ds_review_plan"] == 3
assert counts["ds_readiness"] == 12 and counts["ds_excluded"] == 2
artifact = dict(runs=[one, two], pages=pages, rows=counts, **second)
(out / "results.json").write_text(json.dumps(artifact, indent=2) + "\n")
print(out / "results.json")
