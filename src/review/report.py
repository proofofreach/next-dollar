"""Read one installed schema. Fail closed on missing inputs or incomplete SQL results."""
from datetime import date, timedelta
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def snapshot(query, source, demo=False):
    sql = (HERE / "snapshot.sql").read_text()
    data = json.loads(query(sql))
    settings = data.get("settings")
    if not settings or not data["rows"]:
        raise ValueError("No mature data. Finish the build and rerun the review.")
    checks = data["checks"]
    # The gate ends at the cutoff. Settings end at the last mature spend day.
    cutoff = date.fromisoformat(settings["as_of_date"]) - timedelta(days=settings["maturity_days"])
    if (len({c["check_id"] for c in checks}) != 12 or
            any(c["gate_status"] not in ("pass", "warn") or c["as_of_date"] != settings["as_of_date"]
                or c["mature_through"] != cutoff.isoformat() for c in checks)):
        raise ValueError("Checks failed or belong to a different window. Run readiness and rebuild.")
    eligible = [r for r in data["rows"] if r["eligible"]]
    if not eligible:
        raise ValueError("No campaign has positive spend and at least 30 booked conversions.")
    for row in eligible:
        if row["spend"] <= 0 or [p["id"] for p in row.get("plans") or []] != [0, 1, 2]:
            raise ValueError("Incomplete plans. Check spend, booked outcomes and platform volume.")
        for p in row["plans"]:
            limit = 0.1 if p["id"] == 1 else 0.5
            if abs(p["after"] - row["spend"]) > limit * row["spend"] + 0.02 or p.get("change") is None:
                raise ValueError("A plan exceeds its cap or lacks a projected outcome. Check the planner.")
    for i in range(3):
        if abs(sum(r["plans"][i]["after"] - r["spend"] for r in eligible)) > 0.01 * len(eligible):
            raise ValueError("The proposed spend does not balance. Check the planner before using this review.")
    if demo:
        hidden = (HERE / "hidden.sql").read_text()
        curves = {r["campaign_id"]: r for r in json.loads(query(hidden))}
        if settings["primary_outcome"] != "value":
            raise ValueError("The synthetic comparison requires a value build.")
        for r in eligible:
            c = curves.get(r["id"])
            if not c or abs(c["s0"] - r["spend"]) > 0.006 or abs(c["v0"] - r["value"]) > 0.01:
                raise ValueError("The synthetic curves do not match this build. Rebuild the demo.")
            # Same Hill response as src/sample/truth_scoring.sql. Score the 10% option too.
            for p in r["plans"]:
                p["hidden"] = c["v0"] * ((1 + c["kappa"]) * p["after"] /
                                        (c["kappa"] * c["s0"] + p["after"]) - 1)
        sql += ";\n\n" + hidden
    return dict(data, source=source, sql=sql)


def render(snapshots):
    payload = json.dumps(snapshots, allow_nan=False, separators=(",", ":")).replace("<", "\\u003c")
    return (HERE / "review.html.in").read_text().replace("__SNAPSHOTS__", payload)


def start_preview():
    """Add a collapsible first decision to the checked-in report. The workspace build runs separately."""
    report = (HERE.parents[1] / "docs/budget-review.html").read_text()
    intro = (HERE / "start.html.in").read_text()
    return report.replace("<body>", "<body>" + intro, 1).replace("</main>", "</main></div>", 1)
