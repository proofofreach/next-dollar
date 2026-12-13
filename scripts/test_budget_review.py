"""Browser E2E of the bundled examples. Needs Python Playwright and Chrome, no workspace."""
import json
from pathlib import Path
import sys

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/budget-review.html"
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "data/review-check"
OUT.mkdir(exist_ok=True, parents=True)
results = []
with sync_playwright() as pw:
    browser = pw.chromium.launch(channel="chrome")
    for width in (1380, 768, 390, 320):
        page = browser.new_page(viewport={"width": width, "height": 940})
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("request", lambda request: errors.append(request.url) if request.url.startswith("http") else None)
        page.goto(SOURCE.as_uri())
        page.set_default_timeout(3000)
        el = page.locator

        def fits():
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width

        fits()
        assert "$4.22M" in el("h1").inner_text()
        assert el("#result").inner_text() == "+$39.14M"
        assert "−$9.07M" in el("#lead").inner_text()
        assert "10 passed · 1 warning · 1 not checked" in el("#checks summary").inner_text()
        page.screenshot(path=OUT / f"review-{width}.png")
        page.keyboard.press("Tab")
        assert el(".skip").evaluate("e=>e===document.activeElement")
        el("#response").press("Home")
        assert el("#result").inner_text() == "−$26.35M"
        assert el("h1").inner_text().startswith("Hold")
        for _ in range(40):
            page.keyboard.press("ArrowRight")
        assert el("h1").inner_text().startswith("Hold")
        page.keyboard.press("ArrowRight")
        assert el("h1").inner_text().startswith("Test")
        el('#options input[value="1"]').check()
        assert el("#pct").inner_text() == "41%"
        el("#response").press("End")
        assert el("#result").inner_text() == "+$9.68M"
        assert "−$121.74K" in el("#lead").inner_text()
        el('#options input[value="2"]').check()
        assert el("#result").inner_text() == "−$43.18M"
        assert el("h1").inner_text().startswith("Hold")
        fits()
        el("#example button").click()
        assert el(".detail").first.is_visible()
        el("#reset").click()
        el("#direction").select_option("flip")
        assert el("#count").inner_text().endswith("of 60")
        el("#search").fill("cs-01")
        el("#campaigns button").first.press("Enter")
        assert "+$255,060.16" in el(".detail").first.inner_text()
        fits()
        el("#search").fill("missing-id")
        assert el("#empty").is_visible()
        el("#reset").click()
        el("#direction").select_option("out")
        assert el("#count").inner_text().endswith("of 2")
        el("#source select").select_option("1")
        assert el("#count").inner_text().endswith("of 487")
        assert "cost units" in el("#opposite").inner_text()
        assert "$" not in el("main").inner_text()
        assert "2 not checked" in el("#checks summary").inner_text()
        assert "17.1%" in el("#threshold").inner_text()
        fits()
        el("#more").click()
        assert el("#count").inner_text().startswith("Showing 35")
        el("#example button").click()
        assert el(".detail").first.is_visible()
        el("#reset").click()
        el("#direction").select_option("flip")
        assert el("#count").inner_text().endswith("of 72")
        el("#warning").click()
        assert "NOT CHECKED" in el("#checks").inner_text()
        el("#proof").click()
        assert el("pre").is_visible() and "plan_budget_many" in el("pre").inner_text()
        assert "sample_truth_curves" not in el("pre").inner_text()
        fits()
        assert not errors, errors
        results.append({"width": width, "datasets": 2, "passed": True})
        page.close()
    browser.close()
(OUT / "results.json").write_text(json.dumps(results, indent=2) + "\n")
print(OUT / "results.json")
