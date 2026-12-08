"""Generate the Genie agent definition for one catalog.schema.

  python scripts/build_genie.py --catalog workspace --schema next_dollar_demo --dataset demo > resources/genie/demo.geniespace.json
  python scripts/build_genie.py ... --sql      prints every example and benchmark SQL for testing.
  python scripts/build_genie.py --check --dataset demo
      exits 1 if a benchmark repeats an example or sample question (or its SQL), or if there are fewer than 10 benchmarks.
"""
import argparse
import json
import re
import sys

DATASET_NOTES = {
    "demo": [
        "This agent runs on synthetic B2B data: 80 campaigns in 5 channels over 180 days, with planted parameters. Platform conversions are leads. "
        "Booked conversions are sales-accepted opportunities, dated by the lead's day. Booked value is pipeline dollars. Say the data is synthetic when you quote results.",
    ],
    "criteo": [
        "This agent runs on the Criteo Attribution Modeling for Bidding dataset: 675 anonymized display campaigns over 30 days (CC BY-NC-SA 4.0, Diemert et al. 2017).",
        "Spend is indexed: the 30-day total across all campaigns is $1,000,000. Say 'indexed' when quoting dollar amounts. Dates are a placeholder calendar starting 2017-01-01.",
        "Here platform conversions are every conversion after a click; booked conversions are the ones the advertiser credited to Criteo. There is no booked value.",
    ],
    "custom": [],
}

CORE_INSTRUCTIONS = [
    "'Platform' (also: vendor, reported; leads in B2B) means what the ad platform reports. 'Booked' (also: credited, CRM, our books; opportunities or SAOs in B2B) "
    "means what the advertiser's own records credit to the campaign. 'Value' (also: pipeline) means the money value of booked conversions. Booked numbers are the "
    "advertiser's attribution, not proven incrementality. Never call them 'real' or 'true'. If a user asks for the 'real' number, answer with the booked number "
    "and say it is the advertiser's attribution.",
    "run_settings has one row: the primary outcome (booked or value), the maturity cutoff and the period in days. Budgets and outcomes are totals for that period. "
    "The newest maturity_days days are left out of campaign_economics, the metric view and all plans. For questions about those newest days (recent leads, "
    "what has arrived so far), query campaign_daily WHERE NOT mature; the metric view cannot see them.",
    "For reconciliation questions (shares, cost per lead, cost per opportunity, pipeline per dollar, by channel, week or month), query the metric view "
    "reconciliation_metrics with MEASURE().",
    "Portfolio totals and overall ratios use ALL campaigns. Only when listing or ranking campaigns by a ratio, filter campaign_economics to reliable = true.",
    "For any budget what-if, call budget_summary(...) for the one-row answer or plan_budget(...) for the plan per campaign. Use named arguments. Map words to "
    "arguments: 'add $X' -> extra_budget => X; 'cut $X' -> extra_budget => -X; 'add 10%' or 'next 10%' -> extra_pct => 0.10; 'cut 20%' -> extra_pct => -0.20; "
    "'let campaigns double' -> max_scale => 2.0; 'allow pausing' -> min_scale => 0; 'pessimistic curve' -> elasticity => 0.3; 'optimistic curve' -> "
    "elasticity => 0.7; 'plan on leads' or 'on the platform numbers' -> optimize_on => 'platform'; 'plan on opportunities' -> optimize_on => 'booked'; "
    "'plan on pipeline' -> optimize_on => 'value'. Leave other arguments out. Never pass NULL or the string 'NULL' as an argument. For counts of "
    "campaigns by cap_status or by direction of change, query plan_budget(...) rows.",
    "To judge a plan made on platform numbers, read loss_vs_reference_plan (total shortfall), loss_pct_of_reference and share_of_gain_kept from budget_summary. "
    "loss_at_current_budget is the part that exists before any new money. Never divide a loss by gain_from_extra_budget, and never say the new money alone "
    "loses that share.",
    "When the user asks for a brief, a summary to forward, a recommendation for leadership, how to test a move, how long a test takes or when to read it, "
    "call budget_brief(...) with the same budget "
    "and cap arguments. Present the text rows in seq order under their section names, as short paragraphs or bullets. Use the text as written. Do not add "
    "numbers that are not in the rows. Do not drop the Caveats or the Test before moving sections.",
    "The curve exponent b is an assumption, not an estimate. With one b for every campaign the plan ranks campaigns by average outcome per dollar and the caps "
    "decide how far money moves. When asked how sure we are, show b = 0.3, 0.5 and 0.7 (scenario_summary has all three for the rebalance and the next 10%) "
    "and say the curve is assumed.",
    "When quoting a what-if, state the assumptions used: b, caps, objective and the period in days.",
]
DEMO_INSTRUCTIONS = [
    "truth_scores holds a synthetic check: plans scored under planted hidden curves. Use it for questions about how well the method works. Say it is synthetic. "
    "Report the saturated case, where the method fails, whenever you report the cases where it works. Columns: world is the hidden curve (power_b05, "
    "power_mixed_b, hill_random, and hill_saturated_winners where the most efficient campaigns are the most saturated); scenario is rebalance or next_10pct; "
    "plan is today, pro_rata, platform_led, booked_led, value_led or oracle; share_of_attainable_gain is 1 for the oracle. To compare plans, filter one world "
    "and one scenario and leave out plan = 'oracle'.",
]


def ids(n, prefix):
    # Deterministic, sortable 32-hex ids so the file is stable across runs.
    return [f"{prefix}{i:0{32 - len(prefix)}x}" for i in range(1, n + 1)]


def content(S, dataset):
    """Returns (sample_questions, examples, benchmarks). Examples and benchmarks are (question, sql) pairs."""
    if dataset == "demo":
        examples = [
            ("Where should the next 10% of budget go?",
             f"""SELECT n.campaign_id, n.channel, ROUND(n.spend_after - r.spend_after, 0) AS extra_spend,
       ROUND(n.value_after - r.value_after, 0) AS extra_pipeline
FROM {S}.plan_budget(extra_pct => 0.10) n
JOIN {S}.plan_budget() r USING (campaign_id)
WHERE n.spend_after - r.spend_after > 1
ORDER BY extra_spend DESC
LIMIT 15"""),
            ("Which campaigns look better on lead count than on pipeline?",
             f"""SELECT campaign_id, channel, ROUND(spend, 0) AS spend, ROUND(cpa_platform, 2) AS cost_per_lead, ROUND(value_per_dollar, 2) AS pipeline_per_dollar,
       cpa_quartile_platform, value_quartile
FROM {S}.attribution_swing
WHERE verdict_value = 'Looks better on platform count than on booked value'
ORDER BY quartile_shift_value DESC, spend DESC"""),
            ("What is our lead-to-opportunity rate and cost per opportunity by channel?",
             f"""SELECT `Channel`, MEASURE(`Booked Share`) AS lead_to_opportunity_rate, MEASURE(`CPA Platform`) AS cost_per_lead,
       MEASURE(`CPA Booked`) AS cost_per_opportunity
FROM {S}.reconciliation_metrics
GROUP BY ALL
ORDER BY lead_to_opportunity_rate"""),
            ("Give me a brief I can forward for adding 10% to the budget.",
             f"SELECT section, text FROM {S}.budget_brief(extra_pct => 0.10) ORDER BY seq"),
            ("What would an extra $2M buy if campaigns could double their spend?",
             f"""SELECT budget_after, value_after, gain_total, gain_from_rebalancing, gain_from_extra_budget, value_per_extra_dollar, campaigns_at_max, campaigns_at_min
FROM {S}.budget_summary(extra_budget => 2000000, max_scale => 2.0)"""),
            ("How sure are we about the gain from the next 10%?",
             f"""SELECT elasticity, optimize_on, gain_total, gain_from_rebalancing, gain_from_extra_budget, loss_vs_reference_plan, share_of_gain_kept
FROM {S}.scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY optimize_on, elasticity"""),
        ]
        extra_samples = ["If we planned the budget on lead counts, how much pipeline would we give up?",
                         "How long would it take to test this plan?"]
        # Held-out set. Demo answers after the final build (2026-12-08) are in the comments.
        benchmarks = [
            ("Overall, how many dollars of pipeline did we book for each dollar we spent?",  # reconcile: 22.27
             f"SELECT SUM(booked_value) / SUM(spend) AS pipeline_per_dollar FROM {S}.campaign_economics"),
            ("Which channel gives us the cheapest leads?",  # reconcile: Content Syndication, 58.52
             f"SELECT `Channel`, MEASURE(`CPA Platform`) AS cost_per_lead FROM {S}.reconciliation_metrics GROUP BY ALL ORDER BY cost_per_lead LIMIT 1"),
            ("Which channel produces the least pipeline for the money?",  # reconcile: Content Syndication, 7.43
             f"SELECT `Channel`, MEASURE(`Value per Dollar`) AS pipeline_per_dollar FROM {S}.reconciliation_metrics GROUP BY ALL ORDER BY pipeline_per_dollar LIMIT 1"),
            ("What share of Webinars leads turned into sales-accepted opportunities?",  # reconcile: 0.0683
             f"SELECT MEASURE(`Booked Share`) AS share FROM {S}.reconciliation_metrics WHERE `Channel` = 'Webinars'"),
            ("What is the average pipeline per opportunity on Review Sites?",  # reconcile: 46,029
             f"SELECT MEASURE(`Value per Booked Conversion`) AS pipeline_per_opportunity FROM {S}.reconciliation_metrics WHERE `Channel` = 'Review Sites'"),
            ("How much did we spend on LinkedIn in June 2026?",  # reconcile: 927,409
             f"SELECT MEASURE(`Spend`) AS spend FROM {S}.reconciliation_metrics WHERE `Channel` = 'LinkedIn' AND `Month` = DATE'2026-06-01'"),
            ("How many campaigns have too few opportunities to plan on?",  # scope: 2
             f"SELECT COUNT(*) AS campaigns FROM {S}.campaign_economics WHERE NOT reliable"),
            ("Of the leads from the last 45 days, what share has become an opportunity so far?",  # lag: 0.0362
             f"SELECT SUM(booked_conversions) / SUM(platform_conversions) AS share FROM {S}.campaign_daily WHERE NOT mature"),
            ("If we cut the budget by 15%, how much pipeline is left?",  # what-if: 485,651,701
             f"SELECT value_after FROM {S}.budget_summary(extra_pct => -0.15)"),
            ("Suppose we add $1.5M and plan it on lead counts. How much pipeline do we give up against planning on pipeline?",  # what-if: 74,965,204
             f"SELECT loss_vs_reference_plan FROM {S}.budget_summary(extra_budget => 1500000, optimize_on => 'platform')"),
            ("With a pessimistic curve, what is the total pipeline gain from adding 5%?",  # what-if: 27,896,637
             f"SELECT gain_total FROM {S}.budget_summary(extra_pct => 0.05, elasticity => 0.3)"),
            ("Which five campaigns lose the most budget if we rebalance and allow pausing?",  # what-if: CS-01, CS-16, CS-07, WB-11, CS-05
             f"SELECT campaign_id, channel, spend_change FROM {S}.plan_budget(min_scale => 0) ORDER BY spend_change ASC LIMIT 5"),
            ("How many campaigns hit their upper cap if we add 20%?",  # what-if: 50
             f"SELECT COUNT(*) AS campaigns FROM {S}.plan_budget(extra_pct => 0.20) WHERE cap_status = 'at_max'"),
            ("How long would a test of a $1M increase take before we can read it?",  # brief: test 26 days, read after 71 days
             f"SELECT label, text, value FROM {S}.budget_brief(extra_budget => 1000000) WHERE section = 'Test before moving' ORDER BY seq"),
            ("What is our real cost per opportunity?",  # trap: 1,662.21; the answer must not call it real
             f"SELECT SUM(spend) / SUM(booked_conversions) AS cost_per_opportunity FROM {S}.campaign_economics"),
            ("When the best campaigns are saturated, which plan does best with 10% more budget?",  # truth: pro_rata, 0.73
             f"SELECT plan, assumed_b, share_of_attainable_gain FROM {S}.truth_scores WHERE world = 'hill_saturated_winners' AND scenario = 'next_10pct' "
             f"AND plan <> 'oracle' ORDER BY share_of_attainable_gain DESC LIMIT 1"),
        ]
        categories = ["reconcile"] * 6 + ["scope", "lag"] + ["what-if"] * 5 + ["brief", "trap", "truth"]
    else:
        examples = [
            ("Where should the next 10% of budget go?",
             f"""SELECT n.campaign_id, n.channel, ROUND(n.spend_after - r.spend_after, 0) AS extra_spend,
       ROUND(n.booked_after - r.booked_after, 1) AS extra_booked_conversions
FROM {S}.plan_budget(extra_pct => 0.10) n
JOIN {S}.plan_budget() r USING (campaign_id)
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
       MEASURE(`CPA Booked`) AS cpa_booked
FROM {S}.reconciliation_metrics
GROUP BY ALL
ORDER BY booked_share"""),
            ("Give me a brief I can forward for adding 10% to the budget.",
             f"SELECT section, text FROM {S}.budget_brief(extra_pct => 0.10) ORDER BY seq"),
            ("What would an extra $250K buy if campaigns could double their spend?",
             f"""SELECT budget_after, booked_after, gain_total, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, campaigns_at_max, campaigns_at_min
FROM {S}.budget_summary(extra_budget => 250000, max_scale => 2.0)"""),
            ("How sure are we about the gain from the next 10%?",
             f"""SELECT elasticity, optimize_on, gain_total, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, loss_vs_reference_plan, share_of_gain_kept
FROM {S}.scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY optimize_on, elasticity"""),
        ]
        extra_samples = ["If we planned the budget on the platform count, how many booked conversions would we give up?",
                         "How long would it take to test this plan?"]
        # Held-out set. Criteo answers after the final build (2026-12-08) are in the comments.
        benchmarks = [
            ("What fraction of the platform's conversions did the advertiser credit?",  # reconcile: 0.542
             f"SELECT SUM(booked_conversions) / SUM(platform_conversions) AS share FROM {S}.campaign_economics"),
            ("How many campaigns are too small to plan on?",  # scope: 188
             f"SELECT COUNT(*) AS campaigns FROM {S}.campaign_economics WHERE NOT reliable"),
            ("How many campaigns land in a different CPA quartile depending on which count we use?",  # reconcile: 158
             f"SELECT COUNT(*) AS campaigns FROM {S}.attribution_swing WHERE quartile_shift <> 0"),
            ("How many campaigns have a usable fitted response curve?",  # reconcile: 27
             f"SELECT COUNT(*) AS campaigns FROM {S}.response_curves WHERE status = 'fitted'"),
            ("How much was spent in the first seven days of the data?",  # reconcile: 226,800
             f"SELECT MEASURE(`Spend`) AS spend FROM {S}.reconciliation_metrics WHERE `Date` BETWEEN DATE'2017-01-01' AND DATE'2017-01-07'"),
            ("If we cut the budget by 15%, how many booked conversions are left?",  # what-if: 259,219
             f"SELECT booked_after FROM {S}.budget_summary(extra_pct => -0.15)"),
            ("Suppose we add $50K and plan it on the platform count. How many booked conversions do we give up?",  # what-if: 2,225
             f"SELECT loss_vs_reference_plan FROM {S}.budget_summary(extra_budget => 50000, optimize_on => 'platform')"),
            ("With a pessimistic curve, what is the total gain from adding 5%?",  # what-if: 21,776
             f"SELECT gain_total FROM {S}.budget_summary(extra_pct => 0.05, elasticity => 0.3)"),
            ("Which five campaigns lose the most budget if we rebalance and allow pausing?",  # what-if: C003, C007, C013, C008, C014
             f"SELECT campaign_id, spend_change FROM {S}.plan_budget(min_scale => 0) ORDER BY spend_change ASC LIMIT 5"),
            ("How many campaigns hit their upper cap if we add 20%?",  # what-if: 337
             f"SELECT COUNT(*) AS campaigns FROM {S}.plan_budget(extra_pct => 0.20) WHERE cap_status = 'at_max'"),
            ("How long would a test of a $50K increase take before we can read it?",  # brief: test 19 days, read after 19 days
             f"SELECT label, text, value FROM {S}.budget_brief(extra_budget => 50000) WHERE section = 'Test before moving' ORDER BY seq"),
            ("What is our real CPA?",  # trap: 4.23; must not be called real
             f"SELECT SUM(spend) / SUM(booked_conversions) AS cpa_booked FROM {S}.campaign_economics"),
        ]
        categories = ["reconcile", "scope", "reconcile", "reconcile", "reconcile"] + ["what-if"] * 5 + ["brief", "trap"]
        if dataset == "custom":
            # Drop the question that names dates of the Criteo placeholder calendar.
            keep = [i for i, (q, _) in enumerate(benchmarks) if "first seven days" not in q]
            benchmarks = [benchmarks[i] for i in keep]
            categories = [categories[i] for i in keep]
    samples = [q for q, _ in examples] + extra_samples
    return samples, examples, list(zip(categories, benchmarks))


def build(catalog, schema, dataset):
    S = f"{catalog}.{schema}"
    samples, examples, benchmarks = content(S, dataset)
    q_ids = ids(len(samples) + len(benchmarks), "a")
    i_ids = ids(len(examples) + 1, "b")
    names = ["attribution_swing", "campaign_daily", "campaign_economics", "rebalance_plan", "response_curves", "scenario_summary",
             "run_settings", "brief_next_10pct"] + (["truth_scores"] if dataset == "demo" else [])
    tables = [{"identifier": f"{S}.{t}"} for t in names]
    instructions = DATASET_NOTES[dataset] + CORE_INSTRUCTIONS + (DEMO_INSTRUCTIONS if dataset == "demo" else [])
    return {
        "version": 2,
        "config": {"sample_questions": [{"id": i, "question": [q]} for i, q in zip(q_ids, samples)]},
        "data_sources": {
            "tables": sorted(tables, key=lambda t: t["identifier"]),
            "metric_views": [{"identifier": f"{S}.reconciliation_metrics"}],
        },
        "instructions": {
            "text_instructions": [{"id": i_ids[0], "content": instructions}],
            "example_question_sqls": [{"id": i, "question": [q], "sql": [s]} for i, (q, s) in zip(i_ids[1:], examples)],
            "sql_functions": [{"id": i, "identifier": f"{S}.{f}"} for i, f in zip(ids(3, "c"), ["budget_brief", "budget_summary", "plan_budget"])],
        },
        "benchmarks": {"questions": [
            {"id": i, "question": [q], "answer": [{"format": "SQL", "content": [s]}]}
            for i, (_, (q, s)) in zip(q_ids[len(samples):], benchmarks)]},
    }


def norm(s):
    return re.sub(r"[^a-z0-9 ]", "", s.lower())


def check(dataset):
    samples, examples, benchmarks = content("c.s", dataset)
    bad = []
    if len(benchmarks) < 10:
        bad.append(f"only {len(benchmarks)} benchmarks")
    seen = samples + [q for q, _ in examples]
    ex_sql = {re.sub(r"\s", "", s) for _, s in examples}
    for _, (bq, bs) in benchmarks:
        bw = set(norm(bq).split())
        for q in seen:
            qw = set(norm(q).split())
            jac = len(bw & qw) / max(len(bw | qw), 1)
            if norm(bq).replace(" ", "") == norm(q).replace(" ", "") or jac > 0.8:
                bad.append(f"benchmark {bq!r} overlaps {q!r} (Jaccard {jac:.2f})")
        if re.sub(r"\s", "", bs) in ex_sql:
            bad.append(f"benchmark SQL repeats an example: {bs}")
    for b in bad:
        print(b)
    if not bad:
        print(f"check ok: {dataset}: {len(benchmarks)} benchmarks, no overlap with {len(seen)} examples and sample questions")
    return 1 if bad else 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog")
    ap.add_argument("--schema")
    ap.add_argument("--dataset", choices=sorted(DATASET_NOTES), default="custom")
    ap.add_argument("--sql", action="store_true")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()
    if a.check:
        sys.exit(check(a.dataset))
    if not (a.catalog and a.schema):
        ap.error("--catalog and --schema are required")
    if a.sql:
        _, ex, bm = content(f"{a.catalog}.{a.schema}", a.dataset)
        for q, s in ex:
            print(json.dumps({"kind": "example", "q": q, "sql": s}))
        for c, (q, s) in bm:
            print(json.dumps({"kind": "benchmark", "category": c, "q": q, "sql": s}))
    else:
        print(json.dumps(build(a.catalog, a.schema, a.dataset), indent=1))
