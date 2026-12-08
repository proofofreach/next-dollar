"""Generate the Genie agent definition for one catalog.schema.

  python scripts/build_genie.py --catalog workspace --schema next_dollar_demo --dataset demo > resources/genie/demo.geniespace.json
  python scripts/build_genie.py ... --sql   prints every example and benchmark SQL for testing.
"""
import argparse
import json

DATASET_NOTES = {
    "demo": [
        "This agent runs on synthetic sample data: 120 campaigns across 4 channels over 90 days, with planted parameters (see sample_ground_truth). Say the data is synthetic when quoting results.",
    ],
    "criteo": [
        "This agent runs on the Criteo Attribution Modeling for Bidding dataset: 675 anonymized display campaigns over 30 days (CC BY-NC-SA 4.0, Diemert et al. 2017).",
        "Spend is indexed: the 30-day total across all campaigns is $1,000,000. Say 'indexed' when quoting dollar amounts. Dates are a placeholder calendar starting 2017-01-01.",
        "Here platform conversions are every conversion after a click; booked conversions are the ones the advertiser credited to Criteo.",
    ],
    "custom": [],
}

SAMPLE_QUESTIONS = [
    "Where should the next 10% of budget go?",
    "Which campaigns look better in the platform report than in our books?",
    "What is our booked share by channel?",
    "How many more booked conversions do we get if we rebalance the current budget?",
    "What does the next 10% of budget cost per booked conversion, and how sure are we?",
    "What if we added $250K and let the best campaigns double?",
    "What does trusting the platform report cost us on the next 10%?",
]

CORE_INSTRUCTIONS = [
    "'Platform' (also: vendor, reported, post-click) means conversions the ad platform reports. 'Booked' (also: credited, CRM, our books) means conversions the advertiser's own records credit to the campaign. 'Conversions' or 'CPA' without a qualifier means booked. Booked is the advertiser's attribution, not proven incrementality: never call it 'real' or 'true'.",
    "For reconciliation questions (booked share, overclaimed conversions, CPA by channel, week or month), query the metric view reconciliation_metrics with MEASURE().",
    "Portfolio totals and overall ratios use ALL campaigns. Only when listing or ranking campaigns by a ratio, filter campaign_economics to reliable = true (at least 30 booked conversions).",
    "For any budget what-if (an amount, a cut, a cap, allowing pauses, an elasticity, or optimizing on the platform report), call budget_summary(extra_budget, elasticity, max_scale, min_scale, optimize_on, extra_pct) for the headline or plan_budget(...) with the same arguments for the per-campaign plan. budget_summary already compares against the best rebalance and reports conversions_lost_vs_booked_plan.",
    "Map plain words to arguments: 'add $X' -> extra_budget = X; 'cut $X' -> extra_budget = -X; 'next 10%' or 'add 10%' -> extra_pct = 0.10 (a share of current spend; use it instead of computing dollars); 'cut 20%' -> extra_pct = -0.20; 'let campaigns double' -> max_scale = 2.0; 'allow pausing' -> min_scale = 0; 'on the platform numbers' -> optimize_on = 'platform'. Leave other arguments at their defaults (elasticity 0.5, caps 0.5 to 1.5, booked).",
    "The elasticity b is an assumption, not an estimate. Use 0.5 as the central case; when asked how sure we are, also show 0.3 and 0.7 (scenario_summary has all three for the next 10%). response_curves holds per-campaign fitted b with intervals, as a check only.",
    "When quoting a what-if, state the assumptions used (elasticity, caps, objective).",
]


def ids(n, prefix):
    # Deterministic, sortable 32-hex ids so the file is stable across runs.
    return [f"{prefix}{i:0{32 - len(prefix)}x}" for i in range(1, n + 1)]


def content(S):
    examples = [
        ("Where should the next 10% of budget go?",
         f"""SELECT n.campaign_id, n.channel, ROUND(n.spend_after - r.spend_after, 0) AS extra_spend,
       ROUND(n.booked_after - r.booked_after, 1) AS extra_booked_conversions
FROM {S}.plan_budget(0, 0.5, 1.5, 0.5, 'booked', 0.10) n
JOIN {S}.plan_budget(0, 0.5, 1.5, 0.5, 'booked') r USING (campaign_id)
WHERE n.spend_after - r.spend_after > 1
ORDER BY extra_spend DESC
LIMIT 15"""),
        ("Which campaigns look better in the platform report than in our books?",
         f"""SELECT campaign_id, channel, ROUND(spend, 0) AS spend, ROUND(booked_share, 3) AS booked_share,
       ROUND(cpa_platform, 2) AS cpa_platform, ROUND(cpa_booked, 2) AS cpa_booked,
       cpa_quartile_platform, cpa_quartile_booked
FROM {S}.attribution_swing
WHERE verdict = 'Looks better in platform report'
ORDER BY quartile_shift DESC, spend DESC"""),
        ("What is our booked share and booked CPA by channel?",
         f"""SELECT `Channel`, MEASURE(`Booked Share`) AS booked_share, MEASURE(`CPA Platform`) AS cpa_platform,
       MEASURE(`CPA Booked`) AS cpa_booked, MEASURE(`Spend Without Booked Credit`) AS spend_without_booked_credit
FROM {S}.reconciliation_metrics
GROUP BY ALL
ORDER BY booked_share"""),
        ("What does the next 10% cost per booked conversion under each assumption?",
         f"""SELECT elasticity, optimized_on, gain_from_extra_budget, cost_per_extra_conversion, avg_cpa_before, conversions_lost_vs_booked_plan
FROM {S}.scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY elasticity, optimized_on"""),
        ("What would an extra $250K buy if campaigns could double their spend?",
         f"""SELECT budget_after, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, avg_cpa_after, campaigns_raised, campaigns_cut
FROM {S}.budget_summary(250000, 0.5, 2.0, 0.5, 'booked')"""),
        ("Which campaigns have the worst booked CPA?",
         f"""SELECT campaign_id, channel, ROUND(spend, 0) AS spend, ROUND(booked_conversions, 0) AS booked_conversions, ROUND(cpa_booked, 2) AS cpa_booked
FROM {S}.campaign_economics
WHERE reliable
ORDER BY cpa_booked DESC
LIMIT 10"""),
    ]
    benchmarks = [
        ("What is our overall booked CPA?",
         f"SELECT SUM(spend) / SUM(booked_conversions) AS cpa_booked FROM {S}.campaign_economics"),
        ("What share of platform-reported conversions shows up in our books?",
         f"SELECT SUM(booked_conversions) / SUM(platform_conversions) AS booked_share FROM {S}.campaign_economics"),
        ("How much spend sits in campaigns that look better in the platform report than in our books?",
         f"SELECT SUM(spend) AS spend FROM {S}.attribution_swing WHERE verdict = 'Looks better in platform report'"),
        ("Which channel has the lowest booked share?",
         f"SELECT `Channel`, MEASURE(`Booked Share`) AS booked_share FROM {S}.reconciliation_metrics GROUP BY ALL ORDER BY booked_share LIMIT 1"),
        ("What does the next 10% of budget cost per booked conversion in the central case?",
         f"SELECT cost_per_extra_conversion FROM {S}.scenario_summary WHERE scenario = 'next_10pct' AND optimized_on = 'booked' AND elasticity = 0.5"),
        ("How many fewer booked conversions does the next 10% buy if we allocate it on the platform numbers?",
         f"SELECT conversions_lost_vs_booked_plan FROM {S}.scenario_summary WHERE scenario = 'next_10pct' AND optimized_on = 'platform' AND elasticity = 0.5"),
        ("What does an extra $250K cost per booked conversion if each campaign may double its spend?",
         f"SELECT cost_per_extra_conversion FROM {S}.budget_summary(250000, 0.5, 2.0, 0.5, 'booked')"),
        ("Which campaign has the largest spend?",
         f"SELECT campaign_id, spend FROM {S}.campaign_economics ORDER BY spend DESC LIMIT 1"),
    ]
    return examples, benchmarks


def build(catalog, schema, dataset):
    S = f"{catalog}.{schema}"
    examples, benchmarks = content(S)
    q_ids = ids(len(SAMPLE_QUESTIONS) + len(benchmarks), "a")
    i_ids = ids(len(examples) + 1, "b")
    tables = [{"identifier": f"{S}.{t}"} for t in
              ["attribution_swing", "campaign_daily", "campaign_economics", "rebalance_plan", "response_curves", "scenario_summary"]]
    return {
        "version": 2,
        "config": {"sample_questions": [{"id": i, "question": [q]} for i, q in zip(q_ids, SAMPLE_QUESTIONS)]},
        "data_sources": {
            "tables": sorted(tables, key=lambda t: t["identifier"]),
            "metric_views": [{"identifier": f"{S}.reconciliation_metrics"}],
        },
        "instructions": {
            "text_instructions": [{"id": i_ids[0], "content": DATASET_NOTES[dataset] + CORE_INSTRUCTIONS}],
            "example_question_sqls": [{"id": i, "question": [q], "sql": [s]} for i, (q, s) in zip(i_ids[1:], examples)],
            "sql_functions": [{"id": i, "identifier": f"{S}.{f}"} for i, f in zip(ids(2, "c"), ["budget_summary", "plan_budget"])],
        },
        "benchmarks": {"questions": [
            {"id": i, "question": [q], "answer": [{"format": "SQL", "content": [s]}]}
            for i, (q, s) in zip(q_ids[len(SAMPLE_QUESTIONS):], benchmarks)]},
    }


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog", required=True)
    ap.add_argument("--schema", required=True)
    ap.add_argument("--dataset", choices=sorted(DATASET_NOTES), default="custom")
    ap.add_argument("--sql", action="store_true")
    a = ap.parse_args()
    if a.sql:
        ex, bm = content(f"{a.catalog}.{a.schema}")
        for q, s in ex + bm:
            print(json.dumps({"q": q, "sql": s}))
    else:
        print(json.dumps(build(a.catalog, a.schema, a.dataset), indent=1))
