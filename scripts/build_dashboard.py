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

RED, GREEN, GREY = "#D1495B", "#2A9D8F", "#9AA5B1"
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

VERDICT_COLORS = [
    {"value": "Looks better in platform report", "color": RED},
    {"value": "Looks worse in platform report", "color": GREEN},
    {"value": "Same in both", "color": GREY},
]
VERDICT_VALUE_COLORS = [
    {"value": "Looks better on platform count than on booked value", "color": RED},
    {"value": "Looks worse on platform count than on booked value", "color": GREEN},
    {"value": "Same in both", "color": GREY},
]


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


def counter(name, title, fieldname, fmt, p, desc=None):
    frame = {"title": title, "showTitle": True}
    if desc:
        frame.update({"showDescription": True, "description": desc})
    return {"widget": {"name": name, "queries": q("ds_kpi", [field(fieldname)]),
                       "spec": {"version": 2, "widgetType": "counter",
                                "encodings": {"value": {"fieldName": fieldname, "format": fmt}},
                                "frame": frame}}, "position": p}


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
    """The page "Did the move work?": accepted plans (src/loop/10_loop.sql), predicted against measured change, the
    measured b beside the assumed 0.5, and the two halves. Every dataset runs with an empty ledger."""
    plans_sql = """SELECT CAST(accepted_at AS DATE) AS accepted_on, accepted_by, decided_by,
       CASE WHEN coalesce(extra_pct, 0) = 0 THEN 'rebalance' ELSE concat(format_number(100 * extra_pct, 1), '%') END AS budget_change,
       read_type, status, CASE WHEN read_type = 'early_platform' THEN date_add(effective_from, eval_days - 1) ELSE read_after END AS readable_on, text
FROM plan_readout
UNION ALL
SELECT CAST(NULL AS DATE), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING), 'none', CAST(NULL AS DATE),
       'No plan accepted yet. Accept one in the Start here notebook.'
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
        text("loop-header", "## Did the move work?\n\nWhen you accept a plan in the Start here notebook (step 6), the campaigns it moves are split at random "
             "into two halves: one moves now, one holds. Later builds compare the two halves in booked conversions. Read the status first. "
             "Only status *read* has a verdict; *not_enough_power* means the test cannot tell a weak response from a strong one, not that there "
             f"is no effect.\n\n**{CLAIM_SCOPE}**", pos(0, 0, 12, 4)),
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
    unit = DATASETS[dataset]["value"] if value else DATASETS[dataset]["booked"]
    source = {"demo": "Synthetic B2B", "criteo": "Criteo · 2017", "custom": "Your campaigns"}[dataset]
    caption = ("Compare changes in **" + unit + "** against keeping current spend. "
               "Each cap applies per campaign. Spend is in " + MONEY_UNIT + ". "
               "Use **SQL evidence** to check the numbers.")
    if notebook_url:
        caption += f" [Open the interactive stress test]({notebook_url}) and select **Run all**."
    fmt = dict(MONEY0 if value else INT, decimalPlaces={"type": "max", "places": 2})
    spend = dict(MONEY0, decimalPlaces={"type": "max", "places": 2})
    cols = [("plan", "Plan", None), ("decision", "Next step", None),
            ("shifted", "Spend shifted", spend), ("modeled", "Base change", fmt)]
    if synthetic:
        cols.append(("saturated", "If saturated", fmt))
    cols += [("break_even", "Break-even", PCT1)]
    comparison = table("review-plans", "ds_review_plan", cols, "Which plan merits a test?",
                       "Compare equal budgets. " + ("The saturation case uses hidden synthetic curves. " if synthetic else "") +
                       "Over 100% means even the full projected gain falls short.", pos(0, 3, 12, 5))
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
              pos(0, 8, 6, 8)),
        table("review-flips", "ds_review_flips",
              [("campaign_id", "Campaign", None), ("channel", "Channel", None),
               ("primary_move", "Books", spend), ("platform_move", "Platform", spend)],
              "Where the two plans disagree", "Largest opposite spend changes at ±50%. Positive adds spend. Negative cuts it.",
              pos(6, 8, 6, 8)),
        table("review-health", "ds_review_health",
              [("action", "Input status", None), ("spend_through", "Spend through", None),
               ("spend_days", "Spend days", NUM0), ("data_through", "Data through", None),
               ("eligible", "Eligible", NUM0), ("campaigns", "Total", NUM0), ("budget", "Budget", spend),
               ("warnings", "Warnings", NUM0), ("skipped", "Not checked", NUM0)],
              "What the plan covers", "Positive spend and at least 30 booked conversions. If the comparison is empty, check the build.",
              pos(0, 16, 12, 4)),
        table("review-issues", "ds_review_issues", [("result", "Status", None), ("check_id", "Check", None),
              ("detail", "Finding", None), ("next_step", "Next step", None)],
              "Before changing spend", "Resolve warnings and verify missing comparisons. No rows means all checks passed.",
              pos(0, 20, 12, 5)),
        text("review-limit", "**Model assumptions** · Each campaign’s outcome scales with the square root of spend. "
             "Booked outcomes reflect advertiser attribution. A gain here does not establish incremental impact. "
             "Check the staged daily cost in Start here before accepting.", pos(0, 25, 12, 3))]
    flips_query = layout[3]["widget"]["queries"][0]["query"]
    flips_query["fields"].append(field("gap"))
    flips_query["orders"] = [{"direction": "DESC", "expression": "`gap`"}]
    evidence = [text("sql-header", "# SQL evidence\n\nRun in the installed schema. Start with the shared query, then append one ending. "
                     "The curve only changes gains on raises. Break-even equals losses divided by gains.", pos(0, 0, 12, 3))]
    y = 3
    for key, title, statement in [("plans", "Shared query", common), ("compare", "Plan comparison", summary),
                                  ("stress", "Sensitivity curve", response), ("switch", "Opposite moves", flips),
                                  ("coverage", "Coverage · standalone", health), ("checks", "Input checks · standalone", issues)]:
        height = 4 + (len(statement.splitlines()) + 1) // 2
        evidence.append(text("sql-" + key, f"### {title}\n\n```sql\n{statement.strip()}\n```", pos(0, y, 12, height)))
        y += height
    return layout, evidence, datasets


def build(dataset, primary, notebook_url=None):
    cfg = DATASETS[dataset]
    value = primary == "value"
    lab = {"value": f"Planned on {cfg['value']}", "booked": f"Planned on {cfg['booked_short']}", "platform": f"Planned on {cfg['platform']}"}

    campaigns_sql = f"""SELECT g.campaign_id, g.channel, g.spend, g.platform_conversions, g.booked_conversions, g.booked_share,
       g.cpa_platform, g.cpa_booked, g.cpa_rank_platform, g.cpa_rank_booked, g.booked_value, g.value_per_dollar, g.value_rank,
       s.verdict, s.verdict_value, p.spend_after AS rebalance_spend, p.spend_change AS rebalance_change,
       CASE WHEN p.spend_change > 1 THEN 'Raise' WHEN p.spend_change < -1 THEN 'Cut' ELSE 'Hold' END AS rebalance_action
FROM campaign_economics g
JOIN attribution_swing s USING (campaign_id)
JOIN rebalance_plan p USING (campaign_id)
WHERE g.reliable"""

    kpi_sql = """WITH e AS (SELECT SUM(spend) AS spend, SUM(booked_conversions) AS booked, SUM(platform_conversions) AS platform,
                  SUM(booked_value) AS booked_value FROM campaign_economics),
r AS (SELECT * FROM scenario_summary WHERE elasticity = 0.5 AND scenario = 'next_10pct'),
p AS (SELECT primary_outcome FROM run_settings)
SELECT e.spend / e.booked AS cpa_booked,
       e.booked / e.platform AS booked_share,
       e.booked_value / e.spend AS value_per_dollar,
       (SELECT gain_total FROM r JOIN p ON r.optimize_on = p.primary_outcome) AS plan_gain_next_10pct,
       (SELECT cost_per_extra_conversion FROM r JOIN p ON r.optimize_on = p.primary_outcome) AS marginal_cpa_next_10pct,
       (SELECT value_per_extra_dollar FROM r JOIN p ON r.optimize_on = p.primary_outcome) AS value_per_extra_dollar_next_10pct,
       (SELECT loss_pct_of_reference FROM r WHERE optimize_on = 'platform') AS loss_pct_of_reference
FROM e"""

    case_obj = " ".join(f"WHEN '{k}' THEN '{v}'" for k, v in lab.items())
    scen_sql = f"""SELECT concat('b = ', cast(elasticity AS string)) AS elasticity_label,
       CASE optimize_on {case_obj} END AS plan_rule,
       gain_total
FROM scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY elasticity, optimize_on"""

    brief_sql = "SELECT seq, section, text FROM brief_next_10pct ORDER BY seq"
    verdict_sql = "SELECT verdict, COUNT(*) AS campaigns, SUM(spend) AS spend\nFROM attribution_swing GROUP BY verdict"
    channel_sql = """SELECT `Channel` AS channel, MEASURE(`Booked Share`) AS booked_share, MEASURE(`CPA Platform`) AS cpa_platform,
       MEASURE(`CPA Booked`) AS cpa_booked, MEASURE(`Value per Dollar`) AS value_per_dollar, MEASURE(`Spend`) AS spend
FROM reconciliation_metrics
GROUP BY ALL
ORDER BY cpa_platform"""
    weekly_sql = """SELECT `Week` AS week, MEASURE(`Platform Conversions`) AS platform_conversions, MEASURE(`Booked Conversions`) AS booked_conversions
FROM reconciliation_metrics
GROUP BY ALL
ORDER BY week"""
    weekly_share_sql = """SELECT DATE_TRUNC('WEEK', date) AS week,
       CASE WHEN BOOL_AND(mature) THEN 'Mature' ELSE 'Not yet mature' END AS maturity,
       SUM(booked_conversions) / SUM(platform_conversions) AS booked_share
FROM campaign_daily
GROUP BY ALL
ORDER BY week"""
    truth_sql = """SELECT world,
       CASE plan WHEN 'value_led' THEN 'value_led (shipped, b = 0.5)' ELSE plan END AS plan,
       share_of_attainable_gain, pct_vs_today
FROM truth_scores
WHERE scenario = 'next_10pct' AND plan IN ('pro_rata', 'platform_led', 'booked_led', 'value_led')
  AND (assumed_b = 0.5 OR plan = 'pro_rata')
ORDER BY world, plan"""

    header = ("# Where should the next dollar go?\n\n"
              "**Platform** counts are what the ad platforms report. **Booked** counts are what your own books credit to each campaign. "
              "Check input warnings before acting. "
              "The plans assume one diminishing-returns curve for every campaign (outcome grows with spend^0.5) and keep each campaign "
              "within 50% to 150% of today's spend. If efficient campaigns are saturated, moving spend can hurt. Compare smaller moves in the Budget review notebook. "
              "Ask the linked Genie agent for any other budget, cap or assumption, or for a brief. "
              f"Spend, costs and value are in {MONEY_UNIT}.")
    if value:
        newest = f" The newest {cfg['maturity_days']} days are left out." if cfg["maturity_days"] else ""
        header += (f"\n\nPlatform count = {cfg['platform']}. Booked = {cfg['booked']}, dated by lead day. "
                   f"Value = {cfg['value']}, in {MONEY_UNIT}.{newest}")

    loss_counter = counter("kpi-platform-loss", "Outcome lost by planning on platform numbers", "loss_pct_of_reference", PCT1, None,
                           "Whole budget plus 10%, planned on the platform count, against the same budget planned on the books. b = 0.5.")
    scen_colors = [{"value": lab[primary], "color": GREEN}, {"value": lab["platform"], "color": RED}]
    if value:
        scen_colors.append({"value": lab["booked"], "color": GREY})
    next10 = chart("next-10pct", "ds_scenarios", [field("elasticity_label"), field("plan_rule"), field("gain_total")],
                   {"version": 3, "widgetType": "bar", "mark": {"layout": "group"},
                    "encodings": {"x": {"fieldName": "elasticity_label", "scale": {"type": "categorical"}, "displayName": "Assumed diminishing returns"},
                                  "y": {"fieldName": "gain_total", "scale": {"type": "quantitative"},
                                        "displayName": "Gain against today" + (f" (pipeline, {MONEY_UNIT})" if value else " (booked conversions)"),
                                        "format": MONEY0 if value else INT},
                                  "color": {"fieldName": "plan_rule", "scale": {"type": "categorical", "mappings": scen_colors}, "displayName": "Plan"},
                                  "label": {"show": True}},
                    "frame": frame("Plan gain with 10% more budget: which count you plan on",
                                   "Total gain against today, scored on the books. Assumed curve.")},
                   None)
    rebalance = chart("rebalance-moves", "ds_campaigns", [field("campaign_id"), field("rebalance_change"), field("rebalance_action")],
                      {"version": 3, "widgetType": "bar",
                       "encodings": {"x": {"fieldName": "campaign_id", "scale": {"type": "categorical", "sort": {"by": "value"}}, "displayName": "Campaign"},
                                     "y": {"fieldName": "rebalance_change", "scale": {"type": "quantitative"}, "displayName": "Spend change", "format": MONEY0},
                                     "color": {"fieldName": "rebalance_action", "scale": {"type": "categorical", "mappings": [
                                         {"value": "Raise", "color": GREEN}, {"value": "Cut", "color": RED}, {"value": "Hold", "color": GREY}]}, "displayName": "Action"}},
                       "frame": frame("Rebalance plan: spend change by campaign",
                                      "Money moves toward campaigns with more booked outcome per unit of spend, within 50% to 150% of current spend.")},
                      None, orders=[{"direction": "ASC", "expression": "`rebalance_change`"}])
    brief = chart("brief", "ds_brief", [field("seq"), field("section"), field("text")],
                  {"version": 2, "widgetType": "table",
                   "encodings": {"columns": [{"fieldName": "section", "displayName": "Section"}, {"fieldName": "text", "displayName": "Brief"}]},
                   "frame": frame("Decision brief: add 10%", "From budget_brief(extra_pct => 0.10). Ask Genie for a brief on any other budget.")},
                  None, orders=[{"direction": "ASC", "expression": "`seq`"}])

    table_cols = [("campaign_id", "Campaign", None), ("channel", "Channel", None), ("spend", "Spend", MONEY0),
                  ("platform_conversions", "Platform count", NUM0), ("booked_conversions", "Booked", NUM0),
                  ("booked_share", "Booked share", PCT0), ("cpa_platform", "Cost per platform conv.", MONEY2), ("cpa_booked", "Cost per booked", MONEY2)]
    if value:
        table_cols += [("booked_value", "Pipeline", MONEY0), ("value_per_dollar", "Pipeline per unit of spend", NUM2), ("verdict_value", "Platform vs books", None)]
    else:
        table_cols += [("verdict", "Platform vs books", None)]
    table_cols += [("rebalance_action", "Rebalance", None), ("rebalance_spend", "Spend after rebalance", MONEY0)]
    campaign_table = chart("campaign-table", "ds_campaigns", [field(c) for c, _, _ in table_cols],
                           {"version": 2, "widgetType": "table",
                            "encodings": {"columns": [dict({"fieldName": c, "displayName": d}, **({"format": f} if f else {})) for c, d, f in table_cols]},
                            "frame": {"title": "Campaign detail (campaigns with 30+ booked)", "showTitle": True}},
                           None)
    footer = text("footer", "Booked counts are the advertiser's attribution, not proven incrementality. The diminishing-returns exponent is an assumption: "
                            "scenario_summary shows b = 0.3 and 0.7, and response_curves holds per-campaign fits as a check. Test before moving money. "
                            "On synthetic data this method lost money when the best campaigns were saturated. See docs/truth-scoring.md.", None)

    def place(w, p):
        w["position"] = p
        return w

    # Input checks and the unmatched queue: one row above the footer on every dataset.
    readiness_sql = """SELECT check_id, severity,
       CASE WHEN status = 'pass' AND value IS NULL AND check_id IN ('crm_tieout', 'immature_cohorts')
            THEN 'not checked' ELSE status END AS status, value, threshold, detail, next_step
FROM readiness_report
ORDER BY CASE status WHEN 'fail' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END, check_id"""
    unmatched_sql = """SELECT side, campaign_id, campaign_name, booked_value, booked_conversions, spend
FROM unmatched_campaigns
WHERE size_rank <= 10
ORDER BY side, size_rank"""
    readiness = chart("readiness", "ds_readiness", [field(c) for c in ("check_id", "severity", "status", "value", "threshold", "detail", "next_step")],
                      {"version": 2, "widgetType": "table",
                       "encodings": {"columns": [{"fieldName": "check_id", "displayName": "Check"}, {"fieldName": "severity", "displayName": "Severity"},
                                                 {"fieldName": "status", "displayName": "Status"}, {"fieldName": "value", "displayName": "Value", "format": NUM2},
                                                 {"fieldName": "threshold", "displayName": "Threshold", "format": NUM2},
                                                 {"fieldName": "detail", "displayName": "Detail"},
                                                 {"fieldName": "next_step", "displayName": "Next step"}]},
                       "frame": frame("Input checks of the last build", "Hard checks stop the build. Soft checks warn.")}, None)
    unmatched = chart("unmatched", "ds_unmatched", [field(c) for c in ("side", "campaign_id", "campaign_name", "booked_value", "booked_conversions", "spend")],
                      {"version": 2, "widgetType": "table",
                       "encodings": {"columns": [{"fieldName": "side", "displayName": "Side"}, {"fieldName": "campaign_id", "displayName": "Campaign"},
                                                 {"fieldName": "campaign_name", "displayName": "Name"},
                                                 {"fieldName": "booked_value", "displayName": "Booked value", "format": MONEY0},
                                                 {"fieldName": "booked_conversions", "displayName": "Booked", "format": NUM0},
                                                 {"fieldName": "spend", "displayName": "Spend", "format": MONEY0}]},
                       "frame": frame("Unmatched campaigns (top 10 per side)",
                                      "Booked outcomes with no mapped ad campaign, and spend with no booked outcome. Map them in campaign_map.")}, None)

    if value:
        layout = [
            text("header", header, pos(0, 0, 12, 4)),
            counter("kpi-value-per-dollar", f"{cfg['value'].capitalize()} per unit of spend today", "value_per_dollar", NUM2, pos(0, 4, 2, 3),
                    "Booked value / spend, mature window"),
            counter("kpi-booked-share", f"{cfg['platform'].capitalize()} that became {cfg['booked_short']}", "booked_share", PCT1, pos(2, 4, 2, 3),
                    "Booked / platform count, mature window"),
            counter("kpi-gain", "Plan gain, next 10%", "plan_gain_next_10pct", MONEY0, pos(4, 4, 3, 3),
                    "Assumed curve, b = 0.5. See the chart for the range."),
            counter("kpi-marginal", f"Model: {cfg['value']} per extra unit of spend, next 10%", "value_per_extra_dollar_next_10pct", NUM2, pos(7, 4, 2, 3),
                    "Assumed curve, b = 0.5. Not a measurement."),
            place(loss_counter, pos(9, 4, 3, 3)),
            chart("channel-trap", "ds_channel", [field("channel"), field("cpa_platform")],
                  {"version": 3, "widgetType": "bar",
                   "encodings": {"x": {"fieldName": "cpa_platform", "scale": {"type": "quantitative"}, "displayName": "Cost per lead", "format": MONEY2},
                                 "y": {"fieldName": "channel", "scale": {"type": "categorical", "sort": {"by": "x"}}, "displayName": "Channel"},
                                 "label": {"show": True}},
                   "frame": frame("Cost per lead by channel", "The cheapest leads are not the cheapest pipeline.")},
                  pos(0, 7, 6, 6)),
            chart("channel-trap-value", "ds_channel", [field("channel"), field("value_per_dollar"), field("cpa_platform")],
                  {"version": 3, "widgetType": "bar",
                   "encodings": {"x": {"fieldName": "value_per_dollar", "scale": {"type": "quantitative"}, "displayName": "Pipeline per unit of spend", "format": NUM2},
                                 "y": {"fieldName": "channel", "scale": {"type": "categorical"}, "displayName": "Channel"},
                                 "label": {"show": True}},
                   "frame": frame("Pipeline per unit of spend by channel", "The cheapest leads are not the cheapest pipeline.")},
                  pos(6, 7, 6, 6), orders=[{"direction": "ASC", "expression": "`cpa_platform`"}]),
            chart("swing-scatter", "ds_campaigns", [field("cpa_rank_platform"), field("value_rank"), field("verdict_value"), field("spend"), field("campaign_id")],
                  {"version": 3, "widgetType": "scatter",
                   "encodings": {"x": {"fieldName": "cpa_rank_platform", "scale": {"type": "quantitative"}, "displayName": "Rank on cost per lead (1 = cheapest)"},
                                 "y": {"fieldName": "value_rank", "scale": {"type": "quantitative"}, "displayName": "Rank on pipeline per unit of spend (1 = most)"},
                                 "color": {"fieldName": "verdict_value", "scale": {"type": "categorical", "mappings": VERDICT_VALUE_COLORS}, "displayName": "Quartile change"},
                                 "size": {"fieldName": "spend", "scale": {"type": "quantitative"}, "displayName": "Spend"},
                                 "extra": [{"fieldName": "campaign_id", "displayName": "Campaign"}]},
                   "frame": frame("Same campaigns, two rankings", "Red = looks better on lead count than on pipeline per unit of spend.")},
                  pos(0, 13, 7, 7)),
            chart("weekly-share", "ds_weekly_share", [field("week"), field("booked_share"), field("maturity")],
                  {"version": 3, "widgetType": "line",
                   "encodings": {"x": {"fieldName": "week", "scale": {"type": "temporal"}, "displayName": "Lead week"},
                                 "y": {"fieldName": "booked_share", "scale": {"type": "quantitative"}, "displayName": "Lead-to-opportunity share", "format": PCT1},
                                 "color": {"fieldName": "maturity", "scale": {"type": "categorical", "mappings": [
                                     {"value": "Mature", "color": GREEN}, {"value": "Not yet mature", "color": RED}]}, "displayName": "Window"}},
                   "frame": frame("Lead-to-opportunity share by lead week",
                                  f"The newest {cfg['maturity_days']} days look worse because their opportunities have not arrived yet. The model leaves them out.")},
                  pos(7, 13, 5, 7)),
            place(next10, pos(0, 20, 6, 6)),
            place(rebalance, pos(6, 20, 6, 6)),
            place(brief, pos(0, 26, 12, 10)),
        ]
        y = 36
        if dataset == "demo":
            layout.append(chart("truth", "ds_truth", [field("world"), field("plan"), field("share_of_attainable_gain"), field("pct_vs_today")],
                                {"version": 3, "widgetType": "bar", "mark": {"layout": "group"},
                                 "encodings": {"x": {"fieldName": "world", "scale": {"type": "categorical"}, "displayName": "Hidden curve"},
                                               "y": {"fieldName": "share_of_attainable_gain", "scale": {"type": "quantitative"},
                                                     "displayName": "Share of attainable gain", "format": NUM2},
                                               "color": {"fieldName": "plan", "scale": {"type": "categorical", "mappings": [
                                                   {"value": "pro_rata", "color": GREY}, {"value": "platform_led", "color": RED},
                                                   {"value": "booked_led", "color": "#E9C46A"}, {"value": "value_led (shipped, b = 0.5)", "color": GREEN}]},
                                                         "displayName": "Plan"},
                                               "label": {"show": True}},
                                 "frame": frame("Truth scoring: share of attainable gain, by hidden curve",
                                                "Synthetic data. 1.0 = the best possible plan under the hidden curve. Below 0 = worse than today.")},
                                pos(0, y, 12, 7)))
            y += 7
        layout += [place(campaign_table, pos(0, y, 12, 8)), place(readiness, pos(0, y + 8, 6, 7)), place(unmatched, pos(6, y + 8, 6, 7)),
                   place(footer, pos(0, y + 15, 12, 2))]
    else:
        layout = [
            text("header", header, pos(0, 0, 12, 3)),
            counter("kpi-cpa", "Booked CPA today", "cpa_booked", MONEY2, pos(0, 3, 3, 3), "Spend / booked conversions"),
            counter("kpi-booked-share", "Platform conversions that show up in the books", "booked_share", PCT0, pos(3, 3, 3, 3),
                    "Booked / platform-reported conversions"),
            counter("kpi-marginal", "Model price of the next 10%, per booked conversion", "marginal_cpa_next_10pct", MONEY2, pos(6, 3, 3, 3),
                    "Assumed curve, b = 0.5. Not a measurement."),
            place(loss_counter, pos(9, 3, 3, 3)),
            chart("channel-share", "ds_channel", [field("channel"), field("booked_share"), field("cpa_platform"), field("cpa_booked")],
                  {"version": 3, "widgetType": "bar",
                   "encodings": {"x": {"fieldName": "booked_share", "scale": {"type": "quantitative"}, "displayName": "Booked share", "format": PCT0},
                                 "y": {"fieldName": "channel", "scale": {"type": "categorical"}, "displayName": "Channel"},
                                 "label": {"show": True},
                                 "extra": [{"fieldName": "cpa_platform", "displayName": "CPA (platform)"}, {"fieldName": "cpa_booked", "displayName": "CPA (booked)"}]},
                   "frame": frame("Booked share by channel", "Share of platform-reported conversions that appear in the books. From the reconciliation_metrics metric view.")},
                  pos(0, 6, 6, 6)),
            chart("weekly", "ds_weekly", [field("week"), field("platform_conversions"), field("booked_conversions")],
                  {"version": 3, "widgetType": "line",
                   "encodings": {"x": {"fieldName": "week", "scale": {"type": "temporal"}, "displayName": "Week"},
                                 "y": {"scale": {"type": "quantitative"}, "fields": [
                                     {"fieldName": "platform_conversions", "displayName": "Platform-reported"},
                                     {"fieldName": "booked_conversions", "displayName": "Booked"}]}},
                   "frame": frame("Platform vs booked conversions by week", "The gap is the reconciliation problem.")},
                  pos(6, 6, 6, 6)),
            chart("swing-scatter", "ds_campaigns", [field("cpa_rank_platform"), field("cpa_rank_booked"), field("verdict"), field("spend"), field("campaign_id")],
                  {"version": 3, "widgetType": "scatter",
                   "encodings": {"x": {"fieldName": "cpa_rank_platform", "scale": {"type": "quantitative"}, "displayName": "CPA rank on platform numbers (1 = cheapest)"},
                                 "y": {"fieldName": "cpa_rank_booked", "scale": {"type": "quantitative"}, "displayName": "CPA rank on booked numbers"},
                                 "color": {"fieldName": "verdict", "scale": {"type": "categorical", "mappings": VERDICT_COLORS}, "displayName": "Quartile change"},
                                 "size": {"fieldName": "spend", "scale": {"type": "quantitative"}, "displayName": "Spend"},
                                 "extra": [{"fieldName": "campaign_id", "displayName": "Campaign"}]},
                   "frame": frame("Same campaigns, two rankings", "Points off the diagonal rank differently depending on whose count you use. Red = looks better in the platform report than in the books.")},
                  pos(0, 12, 7, 7)),
            chart("swing-bar", "ds_verdict", [field("verdict"), field("spend"), field("campaigns")],
                  {"version": 3, "widgetType": "bar",
                   "encodings": {"x": {"fieldName": "spend", "scale": {"type": "quantitative"}, "displayName": "Spend", "format": MONEY0},
                                 "y": {"fieldName": "verdict", "scale": {"type": "categorical"}, "displayName": "CPA quartile, platform vs books"},
                                 "color": {"fieldName": "verdict", "scale": {"type": "categorical", "mappings": VERDICT_COLORS}},
                                 "label": {"show": True},
                                 "extra": [{"fieldName": "campaigns", "displayName": "Campaigns"}]},
                   "frame": frame("Spend that changes CPA quartile", "Reliable campaigns (30+ booked conversions) only.")},
                  pos(7, 12, 5, 7)),
            place(next10, pos(0, 19, 6, 6)),
            place(rebalance, pos(6, 19, 6, 6)),
            place(brief, pos(0, 25, 12, 10)),
            place(campaign_table, pos(0, 35, 12, 8)),
            place(readiness, pos(0, 43, 6, 7)),
            place(unmatched, pos(6, 43, 6, 7)),
            place(footer, pos(0, 50, 12, 2)),
        ]

    datasets = [
        {"name": "ds_campaigns", "displayName": "Campaigns", "queryLines": lines(campaigns_sql)},
        {"name": "ds_kpi", "displayName": "Headline numbers", "queryLines": lines(kpi_sql)},
        {"name": "ds_scenarios", "displayName": "Next 10% scenarios", "queryLines": lines(scen_sql)},
        {"name": "ds_channel", "displayName": "Reconciliation by channel", "queryLines": lines(channel_sql)},
        {"name": "ds_brief", "displayName": "Decision brief", "queryLines": lines(brief_sql)},
        {"name": "ds_readiness", "displayName": "Input checks", "queryLines": lines(readiness_sql)},
        {"name": "ds_unmatched", "displayName": "Unmatched campaigns", "queryLines": lines(unmatched_sql)},
    ]
    if value:
        datasets.append({"name": "ds_weekly_share", "displayName": "Lead-to-opportunity share by week", "queryLines": lines(weekly_share_sql)})
        if dataset == "demo":
            datasets.append({"name": "ds_truth", "displayName": "Truth scoring", "queryLines": lines(truth_sql)})
    else:
        datasets += [{"name": "ds_verdict", "displayName": "Attribution swing", "queryLines": lines(verdict_sql)},
                     {"name": "ds_weekly", "displayName": "Reconciliation by week", "queryLines": lines(weekly_sql)}]

    loop_layout, loop_datasets = loop_page()
    review, evidence, review_datasets = review_pages(dataset, primary, notebook_url)
    datasets += loop_datasets + review_datasets
    return {
        "datasets": datasets,
        "pages": [{"name": "budget_review", "displayName": "Budget review", "pageType": "PAGE_TYPE_CANVAS", "layoutVersion": "GRID_V1", "layout": review},
                  {"name": "evidence", "displayName": "SQL evidence", "pageType": "PAGE_TYPE_CANVAS", "layoutVersion": "GRID_V1", "layout": evidence},
                  {"name": "overview", "displayName": "Attribution & growth", "pageType": "PAGE_TYPE_CANVAS", "layoutVersion": "GRID_V1", "layout": layout},
                  {"name": "value_loop", "displayName": "Did the move work?", "pageType": "PAGE_TYPE_CANVAS", "layoutVersion": "GRID_V1",
                   "layout": loop_layout}],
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
