#!/usr/bin/env python3
"""Produce the public example from the two installed sample targets. No custom data exporter."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from review.report import render, snapshot


def fetch(target):
    config = json.loads((ROOT / ".databricks" / "bundle" / target / "variable-overrides.json").read_text())
    schema = "next_dollar_demo" if target == "demo" else "next_dollar"
    if config["schema"] != schema or config["catalog"] != "workspace":
        raise ValueError("Only default sample schemas can be exported. Use the notebook for other data.")

    def query(sql):
        endpoint = "/api/2.0/sql/statements"
        body = dict(statement=sql, warehouse_id=config["warehouse_id"], catalog="workspace", schema=schema,
                    wait_timeout="50s", on_wait_timeout="CONTINUE")
        result = json.loads(subprocess.check_output(["databricks", "api", "post", endpoint, "--json", json.dumps(body)]))
        for _ in range(40):
            if result["status"]["state"] not in ("PENDING", "RUNNING"):
                break
            time.sleep(2)
            result = json.loads(subprocess.check_output(["databricks", "api", "get", endpoint + "/" + result["statement_id"]]))
        if result["status"]["state"] != "SUCCEEDED" or result["manifest"].get("truncated"):
            raise RuntimeError(result["status"])
        return result["result"]["data_array"][0][0]

    demo = target == "demo"
    data = snapshot(query, "Synthetic B2B" if demo else "Criteo · 2017", demo)
    if (len(data["rows"]), data["settings"]["currency"]) != ((80, "USD") if demo else (675, "none")):
        raise ValueError("Unexpected sample. Verify the target before exporting.")
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=["demo", "criteo", "both"], default="both")
    parser.add_argument("--out", type=Path, default=ROOT / "budget-review.html")
    args = parser.parse_args()
    targets = ["demo", "criteo"] if args.target == "both" else [args.target]
    args.out.write_text(render([fetch(t) for t in targets]))
    print(args.out.resolve())
