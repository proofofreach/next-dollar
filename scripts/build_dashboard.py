"""Generate the AI/BI dashboard JSON (bare table names; the bundle sets catalog and schema).
   Usage: python scripts/build_dashboard.py > resources/next_dollar.lvdash.json   |   --sql prints dataset queries"""
import json

CAMPAIGNS_SQL = """SELECT g.campaign_id, g.channel, g.spend, g.platform_conversions, g.booked_conversions, g.booked_share,
       g.cpa_platform, g.cpa_booked, g.cpa_rank_platform, g.cpa_rank_booked,
       s.verdict, p.spend_after AS rebalance_spend, p.spend_change AS rebalance_change,
       CASE WHEN p.spend_change > 1 THEN 'Raise' WHEN p.spend_change < -1 THEN 'Cut' ELSE 'Hold' END AS rebalance_action
FROM campaign_economics g
JOIN attribution_swing s USING (campaign_id)
JOIN rebalance_plan p USING (campaign_id)
WHERE g.reliable"""

KPI_SQL = """WITH e AS (SELECT SUM(spend) AS spend, SUM(booked_conversions) AS booked, SUM(platform_conversions) AS platform FROM campaign_economics),
r AS (SELECT * FROM scenario_summary WHERE elasticity = 0.5)
SELECT e.spend / e.booked AS cpa_booked,
       e.booked / e.platform AS booked_share,
       (SELECT gain_from_rebalancing FROM r WHERE scenario = 'rebalance') AS rebalance_gain,
       (SELECT cost_per_extra_conversion FROM r WHERE scenario = 'next_10pct' AND optimized_on = 'booked') AS marginal_cpa_next_10pct,
       (SELECT conversions_lost_vs_booked_plan / NULLIF(gain_from_extra_budget + conversions_lost_vs_booked_plan, 0)
          FROM r WHERE scenario = 'next_10pct' AND optimized_on = 'platform') AS share_lost_on_platform_numbers
FROM e"""

SCEN_SQL = """SELECT concat('b = ', cast(elasticity AS string)) AS elasticity_label,
       CASE optimized_on WHEN 'booked' THEN 'Allocated on booked CPA' ELSE 'Allocated on platform CPA' END AS allocation_rule,
       gain_from_extra_budget AS booked_from_next_10pct
FROM scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY elasticity, optimized_on"""

VERDICT_SQL = """SELECT verdict, COUNT(*) AS campaigns, SUM(spend) AS spend
FROM attribution_swing GROUP BY verdict"""

CHANNEL_SQL = """SELECT `Channel` AS channel, MEASURE(`Booked Share`) AS booked_share, MEASURE(`CPA Platform`) AS cpa_platform,
       MEASURE(`CPA Booked`) AS cpa_booked, MEASURE(`Spend`) AS spend
FROM reconciliation_metrics
GROUP BY ALL
ORDER BY booked_share"""

WEEKLY_SQL = """SELECT `Week` AS week, MEASURE(`Platform Conversions`) AS platform_conversions, MEASURE(`Booked Conversions`) AS booked_conversions
FROM reconciliation_metrics
GROUP BY ALL
ORDER BY week"""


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


USD2 = {"type": "number-currency", "currencyCode": "USD", "decimalPlaces": {"type": "exact", "places": 2}}
USD0 = {"type": "number-currency", "currencyCode": "USD", "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 0}}
PCT0 = {"type": "number-percent", "decimalPlaces": {"type": "max", "places": 0}}
INT = {"type": "number-plain", "abbreviation": "compact", "decimalPlaces": {"type": "max", "places": 1}}

RED, GREEN, GREY = "#D1495B", "#2A9D8F", "#9AA5B1"
VERDICT_COLORS = [
    {"value": "Looks better in platform report", "color": RED},
    {"value": "Looks worse in platform report", "color": GREEN},
    {"value": "Same in both", "color": GREY},
]
NUM0 = {"type": "number", "decimalPlaces": {"type": "exact", "places": 0}}

header = ("# Where should the next dollar go?\n\n"
          "**Platform** conversions are what the ad platforms report. **Booked** conversions are what your own books credit to each campaign. "
          "The gap between them changes which campaigns look efficient. The budget plans assume diminishing returns (conversions grow with spend^0.5) "
          "and keep each campaign within 50% to 150% of today's spend. Ask the linked Genie agent for any other budget, cap or assumption.")


def chart(name, ds, fields, spec, p, orders=None):
    return {"widget": {"name": name, "queries": q(ds, fields, orders=orders), "spec": spec}, "position": p}


def frame(title, desc):
    return {"title": title, "showTitle": True, "showDescription": True, "description": desc}


layout = [
    text("header", header, pos(0, 0, 12, 3)),
    counter("kpi-cpa", "Booked CPA today", "cpa_booked", USD2, pos(0, 3, 3, 3), "Spend / booked conversions"),
    counter("kpi-booked-share", "Platform conversions that show up in the books", "booked_share", PCT0, pos(3, 3, 3, 3), "Booked / platform-reported conversions"),
    counter("kpi-marginal", "Cost of the next 10% of budget, per booked conversion", "marginal_cpa_next_10pct", USD2, pos(6, 3, 3, 3), "After rebalancing, b = 0.5"),
    counter("kpi-platform-loss", "Next 10% lost by optimizing on platform numbers", "share_lost_on_platform_numbers", PCT0, pos(9, 3, 3, 3), "Share of booked gain lost, b = 0.5"),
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
           "frame": frame("Same campaigns, two rankings", "Points off the diagonal rank differently depending on whose conversion count you trust. Red = looks better in the platform report than in the books.")},
          pos(0, 12, 7, 7)),
    chart("swing-bar", "ds_verdict", [field("verdict"), field("spend"), field("campaigns")],
          {"version": 3, "widgetType": "bar",
           "encodings": {"x": {"fieldName": "spend", "scale": {"type": "quantitative"}, "displayName": "Spend", "format": USD0},
                         "y": {"fieldName": "verdict", "scale": {"type": "categorical"}, "displayName": "CPA quartile, platform vs books"},
                         "color": {"fieldName": "verdict", "scale": {"type": "categorical", "mappings": VERDICT_COLORS}},
                         "label": {"show": True},
                         "extra": [{"fieldName": "campaigns", "displayName": "Campaigns"}]},
           "frame": frame("Spend that changes CPA quartile", "Reliable campaigns (30+ booked conversions) only.")},
          pos(7, 12, 5, 7)),
    chart("next-10pct", "ds_scenarios", [field("elasticity_label"), field("allocation_rule"), field("booked_from_next_10pct")],
          {"version": 3, "widgetType": "bar", "mark": {"layout": "group"},
           "encodings": {"x": {"fieldName": "elasticity_label", "scale": {"type": "categorical"}, "displayName": "Assumed diminishing returns"},
                         "y": {"fieldName": "booked_from_next_10pct", "scale": {"type": "quantitative"}, "displayName": "Booked conversions from the next 10%", "format": INT},
                         "color": {"fieldName": "allocation_rule", "scale": {"type": "categorical", "mappings": [
                             {"value": "Allocated on booked CPA", "color": GREEN}, {"value": "Allocated on platform CPA", "color": RED}]}, "displayName": "Rule"},
                         "label": {"show": True}},
           "frame": frame("The next 10% of budget: whose numbers you optimize on", "Same money, scored on booked conversions, after rebalancing.")},
          pos(0, 19, 6, 6)),
    chart("rebalance-moves", "ds_campaigns", [field("campaign_id"), field("rebalance_change"), field("rebalance_action")],
          {"version": 3, "widgetType": "bar",
           "encodings": {"x": {"fieldName": "campaign_id", "scale": {"type": "categorical", "sort": {"by": "value"}}, "displayName": "Campaign"},
                         "y": {"fieldName": "rebalance_change", "scale": {"type": "quantitative"}, "displayName": "Spend change", "format": USD0},
                         "color": {"fieldName": "rebalance_action", "scale": {"type": "categorical", "mappings": [
                             {"value": "Raise", "color": GREEN}, {"value": "Cut", "color": RED}, {"value": "Hold", "color": GREY}]}, "displayName": "Action"}},
           "frame": frame("Rebalance plan: spend change by campaign", "Same budget. Money moves from high to low marginal CPA, within 50-150% of current spend.")},
          pos(6, 19, 6, 6), orders=[{"direction": "ASC", "expression": "`rebalance_change`"}]),
    chart("campaign-table", "ds_campaigns", [field(f) for f in ["campaign_id", "channel", "spend", "platform_conversions", "booked_conversions", "booked_share",
                                                               "cpa_platform", "cpa_booked", "verdict", "rebalance_action", "rebalance_spend"]],
          {"version": 2, "widgetType": "table",
           "encodings": {"columns": [
               {"fieldName": "campaign_id", "displayName": "Campaign"},
               {"fieldName": "channel", "displayName": "Channel"},
               {"fieldName": "spend", "displayName": "Spend", "format": USD0},
               {"fieldName": "platform_conversions", "displayName": "Platform conv.", "format": NUM0},
               {"fieldName": "booked_conversions", "displayName": "Booked conv.", "format": NUM0},
               {"fieldName": "booked_share", "displayName": "Booked share", "format": PCT0},
               {"fieldName": "cpa_platform", "displayName": "CPA (platform)", "format": USD2},
               {"fieldName": "cpa_booked", "displayName": "CPA (booked)", "format": USD2},
               {"fieldName": "verdict", "displayName": "Platform vs books"},
               {"fieldName": "rebalance_action", "displayName": "Rebalance"},
               {"fieldName": "rebalance_spend", "displayName": "Spend after rebalance", "format": USD0}]},
           "frame": {"title": "Campaign detail (campaigns with 30+ booked conversions)", "showTitle": True}},
          pos(0, 25, 12, 8)),
    text("footer", "Booked conversions are the advertiser's attribution, not proven incrementality. The diminishing-returns exponent is an assumption: "
                   "scenario_summary shows b = 0.3 and 0.7, and response_curves holds per-campaign fits as a check. Test before moving real money.", pos(0, 33, 12, 2)),
]

dashboard = {
    "datasets": [
        {"name": "ds_campaigns", "displayName": "Campaigns", "queryLines": lines(CAMPAIGNS_SQL)},
        {"name": "ds_kpi", "displayName": "Headline numbers", "queryLines": lines(KPI_SQL)},
        {"name": "ds_scenarios", "displayName": "Next 10% scenarios", "queryLines": lines(SCEN_SQL)},
        {"name": "ds_verdict", "displayName": "Attribution swing", "queryLines": lines(VERDICT_SQL)},
        {"name": "ds_channel", "displayName": "Reconciliation by channel", "queryLines": lines(CHANNEL_SQL)},
        {"name": "ds_weekly", "displayName": "Reconciliation by week", "queryLines": lines(WEEKLY_SQL)},
    ],
    "pages": [{"name": "overview", "displayName": "Next dollar", "pageType": "PAGE_TYPE_CANVAS", "layoutVersion": "GRID_V1", "layout": layout}],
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
    import sys
    if len(sys.argv) > 1 and sys.argv[1] == "--sql":
        for d in dashboard["datasets"]:
            print(f"-- {d['name']}\n" + "".join(d["queryLines"]).rstrip() + ";\n")
    else:
        print(json.dumps(dashboard, indent=1))
