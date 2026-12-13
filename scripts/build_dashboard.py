"""Generate the AI/BI dashboard JSON (bare table names; the bundle sets catalog and schema).

  python scripts/build_dashboard.py --dataset demo   > resources/dashboards/demo.lvdash.json
  python scripts/build_dashboard.py --dataset criteo > resources/dashboards/criteo.lvdash.json
  python scripts/build_dashboard.py --dataset demo --sql     prints every dataset query
  --currency <ISO 4217 code> sets the money format (default: the dataset's, USD for demo and custom); --currency none
  shows plain numbers ("cost units"). The math is currency-neutral; only the display changes.
"""
import argparse
import json
from pathlib import Path

DATASETS = {
    "demo": {"platform": "leads", "booked": "sales-accepted opportunities", "booked_short": "opportunities",
             "value": "pipeline", "maturity_days": 45, "primary": "value", "currency": "USD"},
    "criteo": {"platform": "post-click conversions", "booked": "credited conversions", "booked_short": "credited conversions",
               "value": "booked value", "maturity_days": 0, "primary": "booked", "currency": "none"},
    "custom": {"platform": "platform conversions", "booked": "booked conversions", "booked_short": "booked conversions",
               "value": "booked value", "maturity_days": 0, "primary": "booked", "currency": "USD"},
}

MONEY2, MONEY0, MONEY_UNIT = None, None, None  # set by set_currency()


def set_currency(code):
    """Money formats for one currency (ISO 4217), or plain numbers for 'none'."""
    global MONEY2, MONEY0, MONEY_UNIT
    if code.lower() == "none":
        MONEY2 = {"type": "number", "decimalPlaces": {"type": "exact", "places": 2}}
        MONEY0 = {"type": "number-plain", "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 0}}
        MONEY_UNIT = "cost units"
    else:
        MONEY2 = {"type": "number-currency", "currencyCode": code.upper(), "decimalPlaces": {"type": "exact", "places": 2}}
        MONEY0 = {"type": "number-currency", "currencyCode": code.upper(), "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 0}}
        MONEY_UNIT = code.upper()


PCT0 = {"type": "number-percent", "decimalPlaces": {"type": "max", "places": 0}}
PCT1 = {"type": "number-percent", "decimalPlaces": {"type": "exact", "places": 1}}
INT = {"type": "number-plain", "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 1}}
NUM0 = {"type": "number", "decimalPlaces": {"type": "exact", "places": 0}}
NUM2 = {"type": "number", "decimalPlaces": {"type": "exact", "places": 2}}


def lines(sql):
    return [l + "\n" for l in sql.split("\n")]


def field(name, expr=None):
    return {"name": name, "expression": expr or f"`{name}`"}


def q(ds, fields, disagg=True, orders=None):
    query = {"datasetName": ds, "fields": fields, "disaggregated": disagg}
    if orders:
        query["orders"] = orders
    return [{"name": "main_query", "query": query}]


def pos(x, y, w, h):
    return {"x": x, "y": y, "width": w, "height": h}


def text(name, md, p):
    return {"widget": {"name": name, "multilineTextboxSpec": {"lines": [md]}}, "position": p}


def chart(name, ds, fields, spec, p, orders=None):
    return {"widget": {"name": name, "queries": q(ds, fields, orders=orders), "spec": spec}, "position": p}


def frame(title, desc=None):
    f = {"title": title, "showTitle": True}
    if desc:
        f.update({"showDescription": True, "description": desc})
    return f


CLAIM_SCOPE = ("Booked outcomes are your own attribution. This shows how they responded to the spend change. "
               "It does not show incrementality.")


def table(name, ds, cols, title, desc, p):
    return chart(name, ds, [field(c) for c, _, _ in cols],
                 {"version": 2, "widgetType": "table",
                  "encodings": {"columns": [dict({"fieldName": c, "displayName": n}, **({"format": f} if f else {})) for c, n, f in cols]},
                  "frame": frame(title, desc)}, p)


def loop_page():
    """The page "Test results": accepted plans (src/loop/10_loop.sql), predicted against measured change, the
    measured b beside the assumed 0.5, and the two halves. Every dataset runs with an empty ledger."""
    plans_sql = """SELECT CAST(accepted_at AS DATE) AS accepted_on, accepted_by, decided_by,
       CASE WHEN coalesce(extra_pct, 0) = 0 THEN 'rebalance' ELSE concat(format_number(100 * extra_pct, 1), '%') END AS budget_change,
       read_type, status, CASE WHEN read_type = 'early_platform' THEN date_add(effective_from, eval_days - 1) ELSE read_after END AS readable_on, text
FROM plan_readout
UNION ALL
SELECT CAST(NULL AS DATE), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING), 'none', CAST(NULL AS DATE),
       'No plan recorded. Review a plan first. An analyst can stage a test in Company setup, step 6.'
WHERE NOT EXISTS (SELECT 1 FROM plan_ledger WHERE status = 'accepted')
ORDER BY accepted_on DESC NULLS LAST, read_type"""
    change_sql = """SELECT CAST(accepted_at AS DATE) AS accepted_on, read_type, status, predicted_change, predicted_low, predicted_high,
       measured_change, measured_low, measured_high, plain_difference
FROM plan_readout
WHERE read_type <> 'early_platform'
ORDER BY accepted_on DESC"""
    b_sql = """SELECT concat('Plan of ', CAST(CAST(accepted_at AS DATE) AS STRING), ' (', read_type, ')') AS source, status, b, b_low, b_high, assumed_b
FROM plan_readout
WHERE b IS NOT NULL
UNION ALL
SELECT concat('All reads pooled (', n_reads, ')'), 'pooled', b, b_low, b_high, assumed_b FROM response_evidence"""
    halves_sql = """SELECT CAST(p.accepted_at AS DATE) AS accepted_on, l.direction, l.arm, count(*) AS campaigns, count_if(l.small_sample) AS left_out,
       round(avg(l.target_scale), 3) AS planned_scale, round(avg(l.executed_scale), 3) AS executed_scale,
       round(sum(l.n0), 0) AS booked_before, round(sum(l.n1), 0) AS booked_after, round(sum(l.base), 0) AS expected_without_move
FROM plan_readout_lines l JOIN plan_ledger p USING (plan_id)
WHERE l.read_type IN ('booked', 'observational')
GROUP BY ALL
ORDER BY accepted_on DESC, direction, arm"""
    layout = [
        text("loop-header", "# Did the move work?\n\nRead the status and data date first. Only **read** has a verdict. "
             "**not_enough_power** means the result is inconclusive. A staged test compares moved campaigns with a random holdout. "
             "Without a holdout, changes are observational.\n\n" + CLAIM_SCOPE, pos(0, 0, 12, 4)),
        table("loop-plans", "ds_loop_plans", [("accepted_on", "Accepted", None), ("accepted_by", "By", None), ("decided_by", "Decided by", None),
                                              ("budget_change", "Budget change", None), ("read_type", "Read", None), ("status", "Status", None),
                                              ("readable_on", "Readable on (data date)", None), ("text", "What it says", None)],
              "Accepted plans", "One row per plan and read. booked = the test; early_platform = an early signal on the platform count.", pos(0, 4, 12, 6)),
        table("loop-change", "ds_loop_change", [("accepted_on", "Accepted", None), ("read_type", "Read", None), ("status", "Status", None),
                                                ("predicted_change", "Predicted", NUM0), ("predicted_low", "Predicted low (b 0.3)", NUM0),
                                                ("predicted_high", "Predicted high (b 0.7)", NUM0), ("measured_change", "Measured", NUM0),
                                                ("measured_low", "Measured low", NUM0), ("measured_high", "Measured high", NUM0),
                                                ("plain_difference", "Plain difference", NUM0)],
              "Predicted against measured, booked conversions of the half that moved",
              "Measured = the change at the measured b, with the ends of its interval. Plain difference = after minus expected without the move; no interval.",
              pos(0, 10, 12, 5)),
        table("loop-b", "ds_loop_b", [("source", "Source", None), ("status", "Status", None), ("b", "Measured b", NUM2), ("b_low", "Low", NUM2),
                                      ("b_high", "High", NUM2), ("assumed_b", "Assumed b", NUM2)],
              "Measured response exponent beside the assumed 0.5", "The plan assumed b = 0.5. Pooled = every read so far, weighted by precision.",
              pos(0, 15, 6, 6)),
        table("loop-halves", "ds_loop_halves", [("accepted_on", "Accepted", None), ("direction", "Direction", None), ("arm", "Half", None),
                                                ("campaigns", "Campaigns", NUM0), ("left_out", "Left out (small)", NUM0),
                                                ("planned_scale", "Planned scale", NUM2), ("executed_scale", "Executed scale", NUM2),
                                                ("booked_before", "Booked before", NUM0), ("booked_after", "Booked after", NUM0),
                                                ("expected_without_move", "Expected without move", NUM0)],
              "The two halves", "move_now = moved now; hold = the comparison. Executed scale is what the spend data shows.", pos(6, 15, 6, 6)),
    ]
    datasets = [{"name": "ds_loop_plans", "displayName": "Accepted plans", "queryLines": lines(plans_sql)},
                {"name": "ds_loop_change", "displayName": "Predicted against measured", "queryLines": lines(change_sql)},
                {"name": "ds_loop_b", "displayName": "Measured b", "queryLines": lines(b_sql)},
                {"name": "ds_loop_halves", "displayName": "The two halves", "queryLines": lines(halves_sql)}]
    return layout, datasets


def review_pages(dataset, primary, notebook_url=None):
    """Native AI/BI widgets. Use the same allocations as the notebook and show the exact source SQL."""
    folder = Path(__file__).resolve().parents[1] / "src/review"
    prefix, marker, _ = (folder / "snapshot.sql").read_text().partition(",\nallocations as (")
    if not marker:
        raise ValueError("Missing shared plans CTE in snapshot.sql")
    common = prefix + "\n" + (folder / "comparison.sql").read_text()
    value = primary == "value"
    synthetic = dataset == "demo" and value
    replacements = {
        "hidden outcome": """, c.v0 * ((1 + c.kappa) * spend_after
             / (c.kappa * c.s0 + spend_after) - 1) as hidden""",
        "hidden curves": """join (select campaign_id, s0, v0, kappa from sample_truth_curves
        where world = 'hill_saturated_winners') c using (campaign_id)""",
        "saturation": ", sum(hidden) as saturated",
        "synthetic result": ", saturated",
    }
    for name, expression in replacements.items():
        common = common.replace("/* " + name + " */", expression if synthetic else "")
    common = "\n".join(line.rstrip() for line in common.splitlines() if line.strip()) + "\n"
    summary = "select * from review order by plan_id"
    response = """select plan, pct / 100d as realization, gains * pct / 100d - losses as net
from review cross join (select explode(sequence(0, 100, 5)) as pct)
order by plan, realization"""
    flips = """, moves as (
  select campaign_id, channel, spend_before,
         max(spend_after) filter (where plan_id = 0) - spend_before as primary_move,
         max(spend_after) filter (where plan_id = 2) - spend_before as platform_move
  from plans group by campaign_id, channel, spend_before
)
select *, abs(primary_move - platform_move) as gap from moves
where primary_move * platform_move < 0 and (select count(*) from review) = 3
order by gap desc, campaign_id limit 10"""
    moves = """, recent as (
  select campaign_id, max(date) filter (where spend > 0) as last_spend
  from campaign_daily group by campaign_id
), changes as (
  select campaign_id, channel, spend_before,
         round(max(spend_after) filter (where plan_id = 1) - spend_before, 2) as smaller,
         round(max(spend_after) filter (where plan_id = 0) - spend_before, 2) as full_move,
         round(max(spend_after) filter (where plan_id = 2) - spend_before, 2) as platform_move
  from plans group by campaign_id, channel, spend_before
)
select c.*, abs(full_move) as magnitude,
       if(datediff(r.as_of_date, d.last_spend) < 14, 'Recent spend', 'Verify activity') as availability
from changes c join recent d using (campaign_id) cross join run_settings r
where (select count(*) from review) = 3
order by magnitude desc, campaign_id"""
    health = """select r.mature_through as spend_through, r.period_days as spend_days,
       r.as_of_date as data_through, e.eligible, e.campaigns, e.budget,
       case when c.checks <> 12 or c.failed > 0 or not c.matches then 'Stop and rebuild'
            when c.warnings > 0 or c.skipped > 0 then 'Review inputs'
            else 'Checks passed' end as action, c.warnings, c.skipped
from run_settings r
cross join (select count_if(reliable) as eligible, count(*) as campaigns,
                   sum(round(spend, 2)) filter (where reliable) as budget from campaign_economics) e
cross join (select count(distinct check_id) as checks, count_if(status = 'fail') as failed,
                   count_if(status = 'warn') as warnings,
                   count_if(status = 'pass' and value is null
                            and check_id in ('crm_tieout','immature_cohorts')) as skipped,
                   bool_and(as_of_date = (select as_of_date from run_settings)
                            and mature_through = (select date_sub(as_of_date, maturity_days) from run_settings)) as matches
            from readiness_report) c"""
    issues = """select check_id,
       case when status = 'pass' then 'Not checked' else upper(status) end as result,
       detail, next_step
from readiness_report
where status <> 'pass' or (value is null and check_id in ('crm_tieout', 'immature_cohorts'))
order by case status when 'fail' then 0 when 'warn' then 1 else 2 end, check_id"""
    datasets = [{"name": "ds_review_" + key, "displayName": title, "queryLines": lines(query)}
                for key, title, query in [
                    ("plan", "Compare fixed budgets", common + summary),
                    ("stress", "Response sensitivity", common + response),
                    ("flips", "Opposite campaign moves", common + flips),
                    ("health", "Input coverage", health),
                    ("issues", "Checks to review", issues)]]
    datasets.append(dict(name="ds_moves", displayName="Proposed campaign changes", queryLines=lines(common + moves)))
    unit = DATASETS[dataset]["value"] if value else DATASETS[dataset]["booked"]
    source = {"demo": "Synthetic B2B", "criteo": "Criteo · 2017", "custom": "Your campaigns"}[dataset]
    caption = ("Compare projected changes in **" + unit + "** against keeping current spend. "
               "These scenarios assume a response to spend. Each cap applies per campaign. Spend is in " + MONEY_UNIT + ". "
               "See **Data checks** for warnings and **SQL evidence** for calculations.")
    if notebook_url:
        caption += f" [Open the interactive stress test]({notebook_url}) and select **Run all**."
    fmt = dict(MONEY0 if value else INT, decimalPlaces={"type": "max", "places": 2})
    spend = dict(MONEY0, decimalPlaces={"type": "max", "places": 2})
    cols = [("plan", "Plan", None), ("decision", "Next step", None),
            ("shifted", "Spend shifted", spend), ("modeled", "Projected change", fmt)]
    if synthetic:
        cols.append(("saturated", "Synthetic saturation case", fmt))
    cols += [("break_even", "Break-even", PCT1)]
    comparison = table("review-plans", "ds_review_plan", cols, "Which plan merits a test?",
                       "Compare equal budgets. " + ("The saturation case uses hidden synthetic curves. " if synthetic else "") +
                       "Over 100% means even the full projected gain falls short.", pos(0, 7, 12, 5))
    query = comparison["widget"]["queries"][0]["query"]
    query["fields"].append(field("plan_id"))
    query["orders"] = [{"direction": "ASC", "expression": "`plan_id`"}]
    palette = [{"value": label, "color": color} for label, color in [
        ("Rebalance ±50%", "#007B69"), ("Smaller moves ±10%", "#2772B4"), ("Platform count ±50%", "#B44232")]]
    layout = [
        text("review-header", f"# Should we move the budget? · {source}\n\n{caption}", pos(0, 0, 12, 3)),
        comparison,
        chart("review-stress", "ds_review_stress", [field(x) for x in ("realization", "net", "plan")],
              {"version": 3, "widgetType": "line",
               "encodings": {"x": {"fieldName": "realization", "scale": {"type": "quantitative"},
                                    "displayName": "Share of projected gains realized", "format": PCT0},
                             "y": {"fieldName": "net", "scale": {"type": "quantitative"},
                                   "displayName": "Change in " + unit, "format": fmt},
                             "color": {"fieldName": "plan", "scale": {"type": "categorical", "mappings": palette},
                                       "displayName": "Plan"}},
               "frame": frame("What if raises fall short?",
                              "Losses from cuts stay fixed. Below zero, holding spend wins. This is a scenario, not a probability.")},
              pos(0, 12, 6, 8)),
        table("review-flips", "ds_review_flips",
              [("campaign_id", "Campaign", None), ("channel", "Channel", None),
               ("primary_move", "Books", spend), ("platform_move", "Platform", spend)],
              "Where the two plans disagree", "Largest opposite spend changes at ±50%. Positive adds spend. Negative cuts it.",
              pos(6, 12, 6, 8)),
        table("review-health", "ds_review_health",
              [("action", "Input status", None), ("spend_through", "Spend through", None),
               ("spend_days", "Spend days", NUM0), ("data_through", "Data through", None),
               ("eligible", "Eligible", NUM0), ("campaigns", "Total", NUM0), ("budget", "Budget", spend),
               ("warnings", "Warnings", NUM0), ("skipped", "Not checked", NUM0)],
              "What the plan covers", "Positive spend and at least 30 booked conversions. If the comparison is empty, check the build.",
              pos(0, 3, 12, 4)),
        table("review-issues", "ds_review_issues", [("result", "Status", None), ("check_id", "Check", None),
              ("detail", "Finding", None), ("next_step", "Next step", None)],
              "Before changing spend", "Resolve warnings and verify missing comparisons. No rows means all checks passed.",
              pos(0, 20, 12, 5)),
        text("review-limit", "**Model assumptions** · Each campaign’s outcome scales with the square root of spend. "
             "Booked outcomes reflect advertiser attribution. A gain here does not establish incremental impact. "
             "Check daily cost in Company setup before accepting.", pos(0, 25, 12, 3))]
    # Keep the reading order consistent with the visual grid, including narrow screens.
    layout.sort(key=lambda item: (item["position"]["y"], item["position"]["x"]))
    flips_query = next(item["widget"] for item in layout if item["widget"]["name"] == "review-flips")["queries"][0]["query"]
    flips_query["fields"].append(field("gap"))
    flips_query["orders"] = [{"direction": "DESC", "expression": "`gap`"}]
    evidence = [text("sql-header", "# SQL evidence\n\nRun in the installed schema. For plans, curves and moves, append one ending to the shared query. From Coverage onward, run each query on its own. "
                     "The curve only changes gains on raises. Break-even equals losses divided by gains.", pos(0, 0, 12, 3))]
    for key, title, statement in [("plans", "Shared query", common), ("compare", "Plan comparison", summary),
                                  ("stress", "Sensitivity curve", response), ("switch", "Opposite moves", flips),
                                  ("moves", "Campaign moves", moves), ("coverage", "Coverage · standalone", health), ("checks", "Input checks · standalone", issues)]:
        add_sql(evidence, key, title, statement)
    return layout, evidence, datasets


def add_sql(evidence, key, title, statement):
    last = evidence[-1]["position"]
    height = 4 + (len(statement.splitlines()) + 1) // 2
    evidence.append(text("sql-" + key, f"### {title}\n\n```sql\n{statement.strip()}\n```",
                         pos(0, last["y"] + last["height"], 12, height)))


def build(dataset, primary, notebook_url=None):
    cfg = DATASETS[dataset]
    value = primary == "value"
    review, evidence, datasets = review_pages(dataset, primary, notebook_url)
    results, result_datasets = loop_page()
    datasets.extend(result_datasets)

    def dataset_sql(name, title, statement):
        datasets.append({"name": name, "displayName": title, "queryLines": lines(statement)})

    # Match the mature-period totals in the weekly review. Include excluded campaigns in channel economics.
    dataset_sql("ds_channel", "Channel economics", """select channel, sum(spend) as spend,
       try_divide(sum(spend), sum(platform_conversions)) as platform_cost,
       try_divide(sum(spend), sum(booked_conversions)) as booked_cost,
       sum(booked_conversions) as booked,
       try_divide(sum(booked_value), sum(spend)) as value_per_unit,
       try_divide(sum(if(reliable, spend, 0)), sum(spend)) as coverage
from campaign_economics group by channel order by booked_cost nulls last""")
    dataset_sql("ds_weekly", "Weekly attribution", """select `Week` as week,
       measure(`Platform Conversions`) as platform, measure(`Booked Conversions`) as booked
from reconciliation_metrics group by all order by week""")
    platform = "Cost per lead" if dataset == "demo" else "Cost per platform conversion"
    booked = "Cost per opportunity" if dataset == "demo" else "Cost per booked conversion"
    columns = [("channel", "Channel", None), ("spend", "Spend", MONEY0),
               ("platform_cost", platform, MONEY2), ("booked_cost", booked, MONEY2),
               ("booked", cfg["booked_short"].capitalize(), NUM0)]
    if value:
        columns.append(("value_per_unit", cfg["value"].capitalize() + " per unit spent", NUM2))
    columns.append(("coverage", "Eligible spend", PCT1))
    intro = ("Compare Content Syndication with Paid Search. Which buys cheaper leads? Which buys cheaper sales opportunities? "
             "Pipeline measures potential deal value. Check win rates before raising spend." if dataset == "demo" else
             f"Compare {cfg['platform']} with {cfg['booked']}. Verify that platforms count the same event before comparing costs.")
    channels = [
        text("channels-header", "# Which channels earn more budget?\n\n" + intro, pos(0, 0, 12, 3)),
        table("channel-costs", "ds_channel", columns, "What each outcome costs",
              f"All campaigns in the mature window, including exclusions. Spend and costs in {MONEY_UNIT}. Blank ratios lack a denominator.",
              pos(0, 3, 12, 7))]

    for x, key, title in [(0, "platform_cost", platform), (6, "booked_cost", booked)]:
        channels.append(chart("bars-" + key, "ds_channel", [field("channel"), field(key), field("platform_cost")] if x else
                              [field("channel"), field(key)],
                              {"version": 3, "widgetType": "bar",
                               "encodings": {"x": {"fieldName": key, "scale": {"type": "quantitative"},
                                                   "displayName": MONEY_UNIT, "format": MONEY2},
                                             "y": {"fieldName": "channel", "scale": {"type": "categorical"}, "displayName": "Channel"},
                                             "label": {"show": True}},
                               "frame": frame(title, "Lower is better. Compare the two rankings.")},
                              pos(x, 10, 6, 7), orders=[{"direction": "ASC", "expression": "`platform_cost`"}]))
    channels.append(chart("weekly", "ds_weekly", [field(k) for k in ("week", "platform", "booked")],
                          {"version": 3, "widgetType": "line",
                           "encodings": {"x": {"fieldName": "week", "scale": {"type": "temporal"}, "displayName": "Week"},
                                         "y": {"scale": {"type": "quantitative"}, "fields": [
                                             {"fieldName": "platform", "displayName": cfg["platform"].capitalize()},
                                             {"fieldName": "booked", "displayName": cfg["booked"].capitalize()}]}},
                           "frame": frame("Are the two counts moving together?",
                                          "Mature weeks only. First and last weeks can be partial. Check gaps in Data checks.")},
                          pos(0, 17, 12, 7)))

    moves = [
        text("moves-header", "# Where would spend move?\n\n"
             f"Compare changes in {MONEY_UNIT} over the full review period. Positive adds spend. Negative cuts it. "
             "Use the ±10% column for a smaller test. Confirm daily limits and whether campaigns are still running.",
             pos(0, 0, 12, 3)),
        table("campaign-moves", "ds_moves", [
            ("campaign_id", "Campaign", None), ("channel", "Channel", None), ("spend_before", "Current spend", MONEY2),
            ("smaller", "Change ±10%", MONEY2), ("full_move", "Change ±50%", MONEY2),
            ("platform_move", "Platform ±50%", MONEY2), ("availability", "Activity", None)],
            "Same budget, three approaches", "The first two changes use " + cfg[primary] +
            ". The third uses platform counts. Check recent spend. If this table is empty, review Data checks and rebuild.",
            pos(0, 3, 12, 10)),
        table("campaign-excluded", "ds_excluded", [("campaign_id", "Campaign", None), ("channel", "Channel", None),
              ("spend", "Spend", MONEY2), ("booked_conversions", "Booked", NUM2), ("reason", "Reason", None)],
              "Left out of all plans", "Excluded spend stays in place. No rows means every campaign qualified.",
              pos(0, 13, 12, 6))]
    mq = moves[1]["widget"]["queries"][0]["query"]
    mq["fields"].append(field("magnitude"))
    mq["orders"] = [{"direction": "DESC", "expression": "`magnitude`"}]
    dataset_sql("ds_excluded", "Excluded campaigns", """select campaign_id, channel, spend, booked_conversions,
       if(spend <= 0, 'No positive spend', 'Fewer than 30 booked conversions') as reason
from campaign_economics where not reliable order by spend desc""")
    # Keep expansion separate from redistributing the same total budget.
    dataset_sql("ds_brief", "Optional growth scenario", "select seq, section, text from brief_next_10pct order by seq")
    brief = table("growth-brief", "ds_brief", [("section", "Section", None), ("text", "Brief", None)],
                  "Separate scenario · What if the budget grew by 10%?",
                  "This increases total spend. The ±10% column above keeps the total fixed.", pos(0, 19, 12, 9))
    bq = brief["widget"]["queries"][0]["query"]
    bq["fields"].append(field("seq"))
    bq["orders"] = [{"direction": "ASC", "expression": "`seq`"}]
    moves.append(brief)

    readiness_sql = """SELECT check_id, severity,
       CASE WHEN status = 'pass' AND value IS NULL AND check_id IN ('crm_tieout', 'immature_cohorts')
            THEN 'not checked' ELSE status END AS status, value, threshold, detail, next_step
FROM readiness_report
ORDER BY CASE status WHEN 'fail' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END, check_id"""
    unmatched_sql = """SELECT side, campaign_id, campaign_name, booked_value, booked_conversions, spend
FROM unmatched_campaigns
WHERE size_rank <= 10
ORDER BY side, size_rank"""

    dataset_sql("ds_readiness", "All input checks", readiness_sql)
    dataset_sql("ds_unmatched", "Unmatched campaigns", unmatched_sql)
    checks = [
        text("checks-header", "# Can I trust this build?\n\n"
             "Stop on any failed check. Investigate warnings. A missing reference leaves a comparison unverified. "
             "Compare spend and CRM totals with independent reports before approving a test.", pos(0, 0, 12, 3)),
        table("checks-window", "ds_review_health",
              [("action", "Input status", None), ("data_through", "Data through", None),
               ("spend_through", "Mature through", None), ("spend_days", "Spend days", NUM0),
               ("eligible", "Eligible", NUM0), ("campaigns", "Total", NUM0), ("budget", "Eligible spend", MONEY0)],
              "Check the dates first", "A later data date allows time for outcomes to arrive.", pos(0, 3, 12, 4)),
        table("readiness", "ds_readiness", [("check_id", "Check", None), ("status", "Result", None),
              ("severity", "Severity", None), ("detail", "Finding", None), ("next_step", "Next step", None)],
              "All 12 checks", "Hard checks block the build. Soft checks flag an issue for review.", pos(0, 7, 12, 10)),
        table("unmatched", "ds_unmatched", [("side", "Side", None), ("campaign_id", "Campaign", None),
              ("campaign_name", "Name", None), ("booked_value", "Booked value", MONEY0),
              ("booked_conversions", "Booked", NUM2), ("spend", "Spend", MONEY0)],
              "Unmatched campaigns", "Top 10 per side. Verify IDs in Company setup, step 4. No rows means no unmatched campaigns.",
              pos(0, 17, 12, 7))]

    # The exact statements used by the remaining widgets, including the empty test state.
    for ds in datasets:
        if not ds["name"].startswith("ds_review_") and ds["name"] != "ds_moves":
            add_sql(evidence, ds["name"], ds["displayName"], "".join(ds["queryLines"]))

    def page(name, title, layout):
        return dict(name=name, displayName=title, pageType="PAGE_TYPE_CANVAS", layoutVersion="GRID_V1", layout=layout)

    return {
        "datasets": datasets,
        "pages": [page("budget_review", "Budget review", review), page("overview", "Channels", channels),
                  page("campaign_moves", "Campaign moves", moves), page("value_loop", "Test results", results),
                  page("data_checks", "Data checks", checks), page("evidence", "SQL evidence", evidence)],
        "uiSettings": {"theme": {
            "canvasBackgroundColor": {"light": "#F7F7F5", "dark": "#1A1D21"},
            "widgetBackgroundColor": {"light": "#FFFFFF", "dark": "#22262B"},
            "widgetBorderColor": {"light": "#E6E6E3", "dark": "#2E3338"},
            "fontColor": {"light": "#1A1D21", "dark": "#E8EAED"},
            "selectionColor": {"light": "#2272B4", "dark": "#8ACAFF"},
            "visualizationColors": ["#2A9D8F", "#D1495B", "#9AA5B1", "#264653", "#E9C46A", "#F4A261"],
            "widgetHeaderAlignment": "LEFT"}},
    }


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--dataset", choices=sorted(DATASETS), default="custom")
    ap.add_argument("--primary", choices=["value", "booked"], default=None)
    ap.add_argument("--maturity-days", type=int, default=None, help="resolved maturity_days (default: the dataset's)")
    ap.add_argument("--currency", default=None, help="ISO 4217 code, or none for plain numbers")
    ap.add_argument("--notebook-url", help="Workspace link for the interactive review")
    ap.add_argument("--sql", action="store_true")
    a = ap.parse_args()
    set_currency(a.currency or DATASETS[a.dataset]["currency"])
    if a.maturity_days is not None:
        DATASETS[a.dataset]["maturity_days"] = a.maturity_days
    d = build(a.dataset, a.primary or DATASETS[a.dataset]["primary"], a.notebook_url)
    if a.sql:
        for ds in d["datasets"]:
            print(f"-- {ds['name']}\n" + "".join(ds["queryLines"]).rstrip() + ";\n")
    else:
        print(json.dumps(d, indent=1))
