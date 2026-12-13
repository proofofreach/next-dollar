"""Open the HTML returned by two real Databricks notebook tasks in Chrome. Sample targets only."""
from html import escape
import argparse
import base64
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote

from playwright.sync_api import sync_playwright

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("demo_task", type=int)
parser.add_argument("criteo_task", type=int)
args = parser.parse_args()
out = Path(__file__).resolve().parents[1] / "data/workspace-review"
out.mkdir(exist_ok=True, parents=True)
report = []
with sync_playwright() as pw:
    browser = pw.chromium.launch(channel="chrome")
    for target, task, count, threshold in (("demo", args.demo_task, 78, "40.2%"),
                                           ("criteo", args.criteo_task, 487, "17.1%")):
        export = json.loads(subprocess.check_output(["databricks", "jobs", "export-run", str(task), "-o", "json"]))
        content = export["views"][0]["content"]
        encoded = re.search(r"__DATABRICKS_NOTEBOOK_MODEL\s*=\s*['\"]([a-zA-Z0-9+/=]+)", content)
        if not encoded:
            raise ValueError("Cannot locate the notebook model in the run export.")
        model = json.loads(unquote(base64.b64decode(encoded.group(1)).decode()))
        html, = [v["data"]["text/html"] for c in model["commands"] for v in (c.get("results") or {}).get("data", [])
                 if v.get("type") == "mimeBundle" and "text/html" in v["data"]]
        for width in [1380, 390]:
            page = browser.new_page(viewport={"width": width, "height": 950})
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.set_content(f'<iframe style="border:0;width:100%;height:930px" sandbox="allow-scripts allow-same-origin" srcdoc="{escape(html)}"></iframe>')
            el = page.frame_locator("iframe").locator
            el("#options input").first.wait_for(timeout=5000)
            assert str(count) + " of " in el("#period").inner_text()
            assert threshold in el("#threshold").inner_text()
            assert el("body").evaluate("node=>node.scrollWidth <= window.innerWidth")
            assert "CRM total unverified" in el("#warning").inner_text()
            if target == "demo":
                assert "+$39.14M" == el("#result").inner_text()
            else:
                assert "normalized cost units" in el("#opposite").inner_text()
            page.screenshot(path=out / f"{target}-{width}.png")
            el("#response").press("Home")
            assert "Hold" in el("h1").inner_text()
            el('#options input[value="1"]').check()
            assert el("#pct").inner_text() == "0%"
            el("#response").press("End")
            assert el("#pct").inner_text() == "100%"
            el("#example button").click()
            assert el(".detail").first.is_visible()
            el("#proof").click()
            assert el("pre").is_visible() and "plan_budget_many" in el("pre").inner_text()
            assert not errors, errors
            report.append(dict(target=target, task=task, width=width, eligible=count, break_even=threshold, passed=True))
            page.close()
    browser.close()
(out / "results.json").write_text(json.dumps(report, indent=2) + "\n")
print(out / "results.json")
