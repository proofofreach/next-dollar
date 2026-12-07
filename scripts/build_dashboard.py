"""Generate the AI/BI dashboard JSON. Usage: python scripts/build_dashboard.py > dashboards/next_dollar.lvdash.json"""
import json

CAMPAIGNS_SQL = """SELECT g.campaign, g.spend_usd, g.post_click_conversions, g.credited_conversions, g.credit_share,
       g.cpa_post_click, g.cpa_credited, g.cpa_rank_post_click, g.cpa_rank_credited,
       g.cpa_quartile_post_click, g.cpa_quartile_credited, s.verdict,
       p.spend_after AS rebalance_spend, p.spend_change AS rebalance_change,
       CASE WHEN p.spend_change > 1 THEN 'Raise' WHEN p.spend_change < -1 THEN 'Cut' ELSE 'Hold' END AS rebalance_action
FROM campaign_economics_gold g
JOIN attribution_swing_gold s USING (campaign_id)
JOIN reallocation_plan_gold p ON p.campaign_id = g.campaign_id AND p.scenario = 'rebalance' AND p.elasticity = 0.5
WHERE g.reliable"""

KPI_SQL = """WITH e AS (SELECT SUM(spend_usd) AS spend, SUM(credited_conversions) AS credited, SUM(post_click_conversions) AS post_click FROM campaign_economics_gold),
r AS (SELECT * FROM reallocation_summary_gold WHERE elasticity = 0.5)
SELECT e.spend / e.credited AS cpa_credited,
       e.credited / e.post_click AS credit_share,
       (SELECT extra_credited FROM r WHERE scenario = 'rebalance') AS rebalance_gain,
       (SELECT extra_credited / credited_before FROM r WHERE scenario = 'rebalance') AS rebalance_gain_pct,
       (SELECT dollars_moved FROM r WHERE scenario = 'rebalance') AS rebalance_dollars_moved,
       (SELECT marginal_cpa_next_100k FROM r WHERE scenario = 'next_100k') AS marginal_cpa_next_100k,
       (SELECT marginal_cpa_next_100k FROM r WHERE scenario = 'next_100k_vendor_view') AS marginal_cpa_vendor_view
FROM e"""

SCEN_SQL = """SELECT concat('b = ', cast(elasticity AS string)) AS elasticity_label,
       CASE optimized_on WHEN 'credited' THEN 'Allocated on credited CPA' ELSE 'Allocated on vendor post-click CPA' END AS allocation_rule,
       extra_credited_vs_rebalance AS credited_from_next_100k,
       marginal_cpa_next_100k
FROM reallocation_summary_gold
WHERE scenario LIKE 'next_100k%'
ORDER BY elasticity, optimized_on"""

VERDICT_SQL = """SELECT verdict, COUNT(*) AS campaigns, SUM(spend_usd) AS spend_usd
FROM attribution_swing_gold GROUP BY verdict"""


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
    {"value": "Looks better in vendor report", "color": RED},
    {"value": "Looks worse in vendor report", "color": GREEN},
    {"value": "Same in both", "color": GREY},
]

header = ("# Where should the next dollar go?\n\n"
          "487 display campaigns, 30 days, real Criteo traffic (anonymized; spend indexed so the month totals $1M). "
          "**Credited** conversions are the ones the advertiser credited to Criteo. **Post-click** conversions are every conversion after a click, "
          "which is closer to what a vendor report shows. Only 54% of post-click conversions were credited, and the share swings from 26% to 77% between the 10th- and 90th-percentile campaigns. "
          "Reallocation assumes diminishing returns (conversions grow with spend^0.5) and keeps each campaign within 50% to 150% of today's spend.")

layout = [
    text("header", header, pos(0, 0, 12, 3)),
    counter("kpi-cpa", "Credited CPA today", "cpa_credited", USD2, pos(0, 3, 3, 3), "Spend / conversions the advertiser credited"),
    counter("kpi-credit-share", "Share of conversions credited", "credit_share", PCT0, pos(3, 3, 3, 3), "Credited / post-click conversions"),
    counter("kpi-rebalance", "Conversions gained by rebalancing", "rebalance_gain", INT, pos(6, 3, 3, 3), "Same budget, about $200K moved"),
    counter("kpi-marginal", "Cost of the next $100K, per conversion", "marginal_cpa_next_100k", USD2, pos(9, 3, 3, 3), "After rebalancing. Average is $4.23"),
    # Attribution swing
    {"widget": {"name": "swing-scatter",
                "queries": q("ds_campaigns", [field("cpa_rank_post_click"), field("cpa_rank_credited"), field("verdict"), field("spend_usd"), field("campaign")]),
                "spec": {"version": 3, "widgetType": "scatter",
                         "encodings": {
                             "x": {"fieldName": "cpa_rank_post_click", "scale": {"type": "quantitative"}, "displayName": "CPA rank, vendor post-click view (1 = cheapest)"},
                             "y": {"fieldName": "cpa_rank_credited", "scale": {"type": "quantitative"}, "displayName": "CPA rank, advertiser credited view"},
                             "color": {"fieldName": "verdict", "scale": {"type": "categorical", "mappings": VERDICT_COLORS}, "displayName": "Quartile change"},
                             "size": {"fieldName": "spend_usd", "scale": {"type": "quantitative"}, "displayName": "Spend"},
                             "extra": [{"fieldName": "campaign", "displayName": "Campaign"}]},
                         "frame": {"title": "Same campaigns, two rankings", "showTitle": True, "showDescription": True,
                                   "description": "Points off the diagonal rank differently depending on whose conversion count you trust. Red = looks better in the vendor report than in the advertiser's books."}}},
     "position": pos(0, 6, 7, 7)},
    {"widget": {"name": "swing-bar",
                "queries": q("ds_verdict", [field("verdict"), field("spend_usd"), field("campaigns")]),
                "spec": {"version": 3, "widgetType": "bar",
                         "encodings": {
                             "x": {"fieldName": "spend_usd", "scale": {"type": "quantitative"}, "displayName": "Spend", "format": USD0},
                             "y": {"fieldName": "verdict", "scale": {"type": "categorical"}, "displayName": "CPA quartile, vendor vs advertiser"},
                             "color": {"fieldName": "verdict", "scale": {"type": "categorical", "mappings": VERDICT_COLORS}},
                             "label": {"show": True},
                             "extra": [{"fieldName": "campaigns", "displayName": "Campaigns"}]},
                         "frame": {"title": "Spend that changes CPA quartile", "showTitle": True, "showDescription": True,
                                   "description": "$197K sits in campaigns that look better in the vendor report than in the advertiser's books."}}},
     "position": pos(7, 6, 5, 7)},
    # Reallocation
    {"widget": {"name": "next-100k",
                "queries": q("ds_scenarios", [field("elasticity_label"), field("allocation_rule"), field("credited_from_next_100k")]),
                "spec": {"version": 3, "widgetType": "bar", "mark": {"layout": "group"},
                         "encodings": {
                             "x": {"fieldName": "elasticity_label", "scale": {"type": "categorical"}, "displayName": "Assumed diminishing returns"},
                             "y": {"fieldName": "credited_from_next_100k", "scale": {"type": "quantitative"}, "displayName": "Credited conversions from the next $100K", "format": INT},
                             "color": {"fieldName": "allocation_rule", "scale": {"type": "categorical", "mappings": [
                                 {"value": "Allocated on credited CPA", "color": GREEN},
                                 {"value": "Allocated on vendor post-click CPA", "color": RED}]}, "displayName": "Rule"},
                             "label": {"show": True}},
                         "frame": {"title": "The next $100K: whose numbers you optimize on", "showTitle": True, "showDescription": True,
                                   "description": "Allocating by the vendor's post-click CPA buys 36-40% fewer credited conversions than allocating by credited CPA."}}},
     "position": pos(0, 13, 6, 6)},
    {"widget": {"name": "rebalance-moves",
                "queries": q("ds_campaigns", [field("campaign"), field("rebalance_change"), field("rebalance_action")],
                             orders=[{"direction": "ASC", "expression": "`rebalance_change`"}]),
                "spec": {"version": 3, "widgetType": "bar",
                         "encodings": {
                             "x": {"fieldName": "campaign", "scale": {"type": "categorical", "sort": {"by": "value"}}, "displayName": "Campaign"},
                             "y": {"fieldName": "rebalance_change", "scale": {"type": "quantitative"}, "displayName": "Spend change", "format": USD0},
                             "color": {"fieldName": "rebalance_action", "scale": {"type": "categorical", "mappings": [
                                 {"value": "Raise", "color": GREEN}, {"value": "Cut", "color": RED}, {"value": "Hold", "color": GREY}]}, "displayName": "Action"}},
                         "frame": {"title": "Rebalance plan: spend change by campaign", "showTitle": True, "showDescription": True,
                                   "description": "Same budget. Money moves from high to low marginal CPA, within 50-150% of current spend."}}},
     "position": pos(6, 13, 6, 6)},
    {"widget": {"name": "campaign-table",
                "queries": q("ds_campaigns", [field(f) for f in ["campaign", "spend_usd", "post_click_conversions", "credited_conversions", "credit_share",
                                                                 "cpa_post_click", "cpa_credited", "verdict", "rebalance_action", "rebalance_spend"]]),
                "spec": {"version": 2, "widgetType": "table",
                         "encodings": {"columns": [
                             {"fieldName": "campaign", "displayName": "Campaign"},
                             {"fieldName": "spend_usd", "displayName": "Spend", "format": USD0},
                             {"fieldName": "post_click_conversions", "displayName": "Post-click conv.", "format": {"type": "number", "decimalPlaces": {"type": "exact", "places": 0}}},
                             {"fieldName": "credited_conversions", "displayName": "Credited conv.", "format": {"type": "number", "decimalPlaces": {"type": "exact", "places": 0}}},
                             {"fieldName": "credit_share", "displayName": "Credit share", "format": PCT0},
                             {"fieldName": "cpa_post_click", "displayName": "CPA (post-click)", "format": USD2},
                             {"fieldName": "cpa_credited", "displayName": "CPA (credited)", "format": USD2},
                             {"fieldName": "verdict", "displayName": "Vendor vs advertiser"},
                             {"fieldName": "rebalance_action", "displayName": "Rebalance"},
                             {"fieldName": "rebalance_spend", "displayName": "Spend after rebalance", "format": USD0}]},
                         "frame": {"title": "Campaign detail (487 campaigns with 30+ credited conversions)", "showTitle": True}}},
     "position": pos(0, 19, 12, 8)},
    text("footer", "Data: Criteo Attribution Modeling for Bidding dataset (Diemert et al. 2017), CC BY-NC-SA 4.0. "
                   "Campaign IDs are anonymized and cost is a transformed unit; results show method, not findings about real advertisers. "
                   "Diminishing-returns exponent is assumed; see the reallocation notebook for b = 0.3 and 0.7.", pos(0, 27, 12, 2)),
]

dashboard = {
    "datasets": [
        {"name": "ds_campaigns", "displayName": "Campaigns", "queryLines": lines(CAMPAIGNS_SQL)},
        {"name": "ds_kpi", "displayName": "Headline numbers", "queryLines": lines(KPI_SQL)},
        {"name": "ds_scenarios", "displayName": "Next $100K scenarios", "queryLines": lines(SCEN_SQL)},
        {"name": "ds_verdict", "displayName": "Attribution swing", "queryLines": lines(VERDICT_SQL)},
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
