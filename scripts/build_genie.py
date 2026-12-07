"""Generate the Genie space definition. Usage: python scripts/build_genie.py > genie/genie_space.json
   python scripts/build_genie.py --sql   prints every example and benchmark SQL for testing."""
import json
import sys
import uuid

S = "workspace.next_dollar"


def ids(n, prefix):
    # Deterministic, sortable 32-hex ids so the file is stable across runs.
    return [f"{prefix}{i:0{32 - len(prefix)}x}" for i in range(1, n + 1)]


SAMPLE_QUESTIONS = [
    "Where should the next $100K go?",
    "Which campaigns look better in the vendor report than in our own books?",
    "How many more credited conversions do we get if we rebalance the current budget?",
    "Which 10 campaigns should we cut first?",
    "What does the next $100K cost per credited conversion, and how sure are we?",
    "What if we added $250K and let the best campaigns double?",
    "If finance cuts $150K, where should it come from?",
]

TEXT_INSTRUCTIONS = [
    "This space answers budget questions for a marketing leader over 30 days of anonymized Criteo display campaigns.",
    "Spend columns (spend_usd, spend_before, spend_after, spend_change) are indexed: the 30-day total is rescaled to $1,000,000. Always say 'indexed' when quoting dollar amounts.",
    "'Conversions' or 'CPA' without a qualifier means the credited view (credited_conversions, cpa_credited): conversions the advertiser credited to Criteo. 'Vendor view', 'vendor report' or 'post-click' means post_click_conversions and cpa_post_click.",
    "Portfolio totals and overall ratios (overall CPA, overall credit share, total spend, largest spender) use ALL campaigns: never filter by reliable for these.",
    "Only when listing or ranking campaigns by a ratio (CPA, credit share), filter campaign_economics_gold to reliable = true (at least 30 credited conversions), unless the user asks for all campaigns.",
    "In reallocation tables, use elasticity = 0.5 as the central case. When asked how sure we are, show 0.3 and 0.7 as the range and say the elasticity is an assumption, not an estimate.",
    "'Where should the next $100K go' means the per-campaign difference in spend_after between scenario 'next_100k' and scenario 'rebalance' at the same elasticity.",
    "Refer to campaigns by the campaign label (C001 = largest spender), not campaign_id.",
    "For any budget what-if (a different amount, a cut, a different cap, allowing pauses, a different elasticity, or optimizing on the vendor report), call the functions instead of the reallocation tables: budget_summary(extra_budget, elasticity, max_scale, min_scale, optimize_on) for the headline, plan_budget(...) with the same arguments for the per-campaign plan. The reallocation tables only hold +$100K with caps of 50-150%.",
    "Map plain words to arguments: 'add $X' -> extra_budget = X; 'cut $X' -> extra_budget = -X; 'let campaigns double' -> max_scale = 2.0; 'allow pausing' -> min_scale = 0; 'on the vendor numbers' or 'on post-click' -> optimize_on = 'post_click'. To compare the vendor-led and credited plans, call budget_summary once with each value and compare gain_from_extra_budget. Leave unspecified arguments at their defaults.",
    "When quoting a what-if, state the assumptions used (elasticity, caps, objective) and that results cover the 487 reliable campaigns ($941K of indexed spend).",
]

EXAMPLES = [
    ("Where should the next $100K go?",
     f"""SELECT n.campaign, ROUND(n.spend_after - r.spend_after, 0) AS extra_spend_usd_indexed,
       ROUND(n.credited_after - r.credited_after, 1) AS extra_credited_conversions
FROM {S}.reallocation_plan_gold n
JOIN {S}.reallocation_plan_gold r ON r.campaign_id = n.campaign_id AND r.elasticity = n.elasticity AND r.scenario = 'rebalance'
WHERE n.scenario = 'next_100k' AND n.elasticity = 0.5 AND n.spend_after - r.spend_after > 1
ORDER BY extra_spend_usd_indexed DESC
LIMIT 15"""),
    ("Which campaigns look better in the vendor report than in our books?",
     f"""SELECT campaign, ROUND(spend_usd, 0) AS spend_usd_indexed, ROUND(credit_share, 3) AS credit_share,
       ROUND(cpa_post_click, 2) AS cpa_vendor_view, ROUND(cpa_credited, 2) AS cpa_credited,
       cpa_quartile_post_click, cpa_quartile_credited
FROM {S}.attribution_swing_gold
WHERE verdict = 'Looks better in vendor report'
ORDER BY quartile_shift DESC, spend_usd DESC"""),
    ("What does rebalancing the current budget gain, under each assumption?",
     f"""SELECT elasticity, ROUND(extra_credited, 0) AS extra_credited_conversions,
       ROUND(extra_credited / credited_before, 3) AS pct_gain, ROUND(dollars_moved, 0) AS dollars_moved_indexed,
       campaigns_cut, campaigns_raised
FROM {S}.reallocation_summary_gold
WHERE scenario = 'rebalance'
ORDER BY elasticity"""),
    ("What do we lose if we allocate the next $100K on the vendor report?",
     f"""SELECT a.elasticity,
       ROUND(a.extra_credited_vs_rebalance, 0) AS credited_from_100k_on_our_numbers,
       ROUND(b.extra_credited_vs_rebalance, 0) AS credited_from_100k_on_vendor_numbers,
       ROUND(a.extra_credited_vs_rebalance - b.extra_credited_vs_rebalance, 0) AS credited_conversions_lost,
       ROUND(a.marginal_cpa_next_100k, 2) AS cpa_on_our_numbers, ROUND(b.marginal_cpa_next_100k, 2) AS cpa_on_vendor_numbers
FROM {S}.reallocation_summary_gold a
JOIN {S}.reallocation_summary_gold b ON b.elasticity = a.elasticity AND b.scenario = 'next_100k_vendor_view'
WHERE a.scenario = 'next_100k'
ORDER BY a.elasticity"""),
    ("What would an extra $250K buy if campaigns could double their spend?",
     f"""SELECT budget_after, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, avg_cpa_after, campaigns_raised, campaigns_cut
FROM {S}.budget_summary(250000, 0.5, 2.0, 0.5, 'credited')"""),
    ("If we cut $150K, which campaigns lose budget?",
     f"""SELECT campaign, spend_before, spend_after, spend_change, credited_change
FROM {S}.plan_budget(-150000, 0.5, 1.5, 0.5, 'credited')
WHERE spend_change < -1
ORDER BY spend_change ASC
LIMIT 20"""),
    ("Which campaigns have the worst credited CPA?",
     f"""SELECT campaign, ROUND(spend_usd, 0) AS spend_usd_indexed, ROUND(credited_conversions, 0) AS credited_conversions,
       ROUND(cpa_credited, 2) AS cpa_credited
FROM {S}.campaign_economics_gold
WHERE reliable
ORDER BY cpa_credited DESC
LIMIT 10"""),
]

BENCHMARKS = [
    ("What is our overall credited CPA?",
     f"SELECT SUM(spend_usd) / SUM(credited_conversions) AS cpa_credited FROM {S}.campaign_economics_gold"),
    ("What share of post-click conversions did the advertiser credit to Criteo?",
     f"SELECT SUM(credited_conversions) / SUM(post_click_conversions) AS credit_share FROM {S}.campaign_economics_gold"),
    ("How much indexed spend sits in campaigns that look better in the vendor report than in our books?",
     f"SELECT SUM(spend_usd) AS spend_usd FROM {S}.attribution_swing_gold WHERE verdict = 'Looks better in vendor report'"),
    ("What does the next $100K cost per credited conversion in the central case?",
     f"SELECT marginal_cpa_next_100k FROM {S}.reallocation_summary_gold WHERE scenario = 'next_100k' AND elasticity = 0.5"),
    ("How many fewer credited conversions does the next $100K buy if we allocate it on the vendor's post-click numbers?",
     f"SELECT conversions_lost_vs_credited_plan FROM {S}.budget_summary(100000, 0.5, 1.5, 0.5, 'post_click')"),
    ("Which 10 campaigns should we cut the most in the rebalance?",
     f"""SELECT campaign, spend_change FROM {S}.reallocation_plan_gold
WHERE scenario = 'rebalance' AND elasticity = 0.5 ORDER BY spend_change ASC LIMIT 10"""),
    ("What does an extra $250K cost per credited conversion if each campaign may double its spend?",
     f"SELECT cost_per_extra_conversion FROM {S}.budget_summary(250000, 0.5, 2.0, 0.5, 'credited')"),
    ("If we cut the budget by $150K and rebalance what is left, how many credited conversions do we end up with?",
     f"SELECT credited_after FROM {S}.budget_summary(-150000, 0.5, 1.5, 0.5, 'credited')"),
    ("Which campaign has the largest indexed spend?",
     f"SELECT campaign, spend_usd FROM {S}.campaign_economics_gold ORDER BY spend_usd DESC LIMIT 1"),
]

FUNCTIONS = [f"{S}.budget_summary", f"{S}.plan_budget"]

TABLES = {
    f"{S}.attribution_swing_gold": None,
    f"{S}.campaign_economics_gold": [
        {"column_name": "campaign", "description": ["Readable campaign label. C001 is the largest spender."], "synonyms": ["campaign name", "campaign label"]},
        {"column_name": "campaign_id", "description": ["Anonymized Criteo campaign id. Prefer the campaign label in answers."]},
        {"column_name": "cpa_credited", "synonyms": ["CPA", "cost per acquisition", "cost per conversion", "real CPA"]},
        {"column_name": "cpa_post_click", "synonyms": ["vendor CPA", "post-click CPA", "platform-reported CPA"]},
        {"column_name": "credit_share", "synonyms": ["credit rate", "attribution rate"]},
        {"column_name": "credited_conversions", "synonyms": ["conversions", "credited conversions", "attributed conversions"]},
        {"column_name": "post_click_conversions", "synonyms": ["vendor conversions", "post-click conversions", "platform conversions"]},
        {"column_name": "spend_usd", "description": ["Indexed spend: the 30-day total across all campaigns is $1,000,000."], "synonyms": ["spend", "cost", "budget"]},
    ],
    f"{S}.daily_trend_gold": None,
    f"{S}.reallocation_plan_gold": None,
    f"{S}.reallocation_summary_gold": None,
}


def build():
    q_ids = ids(len(SAMPLE_QUESTIONS) + len(BENCHMARKS), "a")
    i_ids = ids(len(EXAMPLES) + 1, "b")
    tables = []
    for ident in sorted(TABLES):
        t = {"identifier": ident}
        if TABLES[ident]:
            t["column_configs"] = sorted(TABLES[ident], key=lambda c: c["column_name"])
        tables.append(t)
    return {
        "version": 2,
        "config": {"sample_questions": [{"id": i, "question": [q]} for i, q in zip(q_ids, SAMPLE_QUESTIONS)]},
        "data_sources": {"tables": tables},
        "instructions": {
            "text_instructions": [{"id": i_ids[0], "content": TEXT_INSTRUCTIONS}],
            "example_question_sqls": [{"id": i, "question": [q], "sql": [s]} for i, (q, s) in zip(i_ids[1:], EXAMPLES)],
            "sql_functions": [{"id": i, "identifier": f} for i, f in zip(ids(len(FUNCTIONS), "c"), FUNCTIONS)],
        },
        "benchmarks": {"questions": [
            {"id": i, "question": [q], "answer": [{"format": "SQL", "content": [s]}]}
            for i, (q, s) in zip(q_ids[len(SAMPLE_QUESTIONS):], BENCHMARKS)]},
    }


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--sql":
        for q, s in EXAMPLES + BENCHMARKS:
            print(json.dumps({"q": q, "sql": s}))
    else:
        print(json.dumps(build(), indent=1))
