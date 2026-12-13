"""Exercise the sample notebook's HTML in a sandboxed frame, with no workspace connection."""
from html import escape
import json
from pathlib import Path
import sys

from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "src"))
from review.report import start_preview

out = root / "data/start-here-check"
out.mkdir(parents=True, exist_ok=True)
results = []
with sync_playwright() as pw:
    browser = pw.chromium.launch(channel="chrome")
    for width in (1380, 768, 390, 320):
        page = browser.new_page(viewport=dict(width=width, height=860))
        page.set_default_timeout(3500)
        errors = []
        page.on("pageerror", lambda err: errors.append(str(err)))
        page.on("request", lambda req: errors.append(req.url) if req.url.startswith("http") else None)
        page.set_content(f'<body style="margin:0"><iframe sandbox="allow-scripts allow-same-origin" '
                         f'style="width:100%;height:856px;border:0" srcdoc="{escape(start_preview())}"></iframe>')
        el = page.frame_locator("iframe").locator
        assert "$2,955.19" in el("#first").inner_text()
        assert not el("#response").is_visible()
        assert el("body").evaluate("b=>b.scrollWidth<=innerWidth")
        page.screenshot(path=out / f"start-{width}.png")
        el("#try").press("Enter")
        assert el("#response").is_visible()
        el("#response").press("Home")
        for _ in range(40):
            el("#response").press("ArrowRight")
        assert "Hold" in el("#title").inner_text()
        el("#response").press("ArrowRight")
        assert "Test" in el("#title").inner_text()
        el('#options input[value="1"]').check()
        assert el("#pct").inner_text() == "41%"
        el("#proof").click()
        assert "plan_budget_many" in el("#sql pre").inner_text()
        el("#try").click()
        assert not el("#response").is_visible()
        assert not errors, errors
        page.close()
        results.append(dict(width=width, passed=True))
    browser.close()
(out / "browser.json").write_text(json.dumps(results, indent=2) + "\n")
print(out / "browser.json")
