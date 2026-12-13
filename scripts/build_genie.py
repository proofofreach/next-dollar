"""Generate the Genie agent definition for one catalog.schema.

  python scripts/build_genie.py --catalog workspace --schema next_dollar_demo --dataset demo > resources/genie/demo.geniespace.json
  python scripts/build_genie.py ... --sql      prints every example and benchmark SQL for testing.
  python scripts/build_genie.py --check --dataset demo
      exits 1 if a benchmark repeats an example or sample question (or its SQL), if there are fewer than 10 benchmarks,
      or if a regression question is malformed (see check()).

Benchmark layers, by ID prefix: a = held-out benchmarks (hand-written), e = trap seeds (hand-written, TRAP_SEEDS),
d = regression questions (LLM paraphrases reviewed by a person, resources/genie/regression/<dataset>.json; each inherits
its parent's SQL). The model writes questions only; no model writes an expected answer.
"""
import argparse
import json
import os
import re
import sys

DATASET_NOTES = {
    "demo": [
        "This agent runs on synthetic B2B data: 80 campaigns in 5 channels over 180 days, with planted parameters. Platform conversions are leads. "
        "Booked conversions are sales-accepted opportunities, dated by the lead's day. Booked value is pipeline value. Say the data is synthetic when you quote results.",
    ],
    "criteo": [
        "This agent runs on the Criteo Attribution Modeling for Bidding dataset: 675 anonymized display campaigns over 30 days (CC BY-NC-SA 4.0, Diemert et al. 2017).",
        "Spend is in cost units, not a currency: Criteo's cost field is a transformed price, and the build indexes it so that the 30-day total across all campaigns is 1,000,000 cost units. Say 'cost units' when you quote spend or a cost. Dates are a placeholder calendar starting 2017-01-01.",
        "Here platform conversions are every conversion after a click; booked conversions are the ones the advertiser credited to Criteo. There is no booked value.",
    ],
    "custom": [
        "The primary metric can change with the data. In budget_summary, a loss measured in conversions must explicitly pass "
        "score_on => 'booked', including when optimize_on => 'platform'. Otherwise loss_vs_reference_plan may be money. "
        "For a loss measured in money pass score_on => 'value'. Check the unit before reporting a loss.",
    ],
}

CORE_INSTRUCTIONS = [
    "'Platform' (also: vendor, reported; leads in B2B) means what the ad platform reports. 'Booked' (also: credited, CRM, our books; opportunities or SAOs in B2B) "
    "means what the advertiser's own records credit to the campaign. 'Value' (also: pipeline) means the money value of booked conversions. Booked numbers are the "
    "advertiser's attribution, not proven incrementality. Never call them 'real' or 'true'. If a user asks for the 'real' number, answer with the booked number "
    "and say it is the advertiser's attribution.",
    "run_settings has one row: the primary outcome (booked or value), the maturity cutoff and the period in days. Budgets and outcomes are totals for that period. "
    "The newest maturity_days days are left out of campaign_economics, the metric view and all plans. For questions about those newest days (recent leads, "
    "what has arrived so far), query campaign_daily WHERE NOT mature; the metric view cannot see them.",
    "For reconciliation questions (shares, cost per lead, cost per opportunity, pipeline per unit of spend, by channel, week or month), query the metric view "
    "reconciliation_metrics with MEASURE().",
    "Portfolio totals and overall ratios use ALL campaigns. Only when listing or ranking campaigns by a ratio, filter campaign_economics to reliable = true.",
    "For any budget what-if, call budget_summary(...) for the one-row answer or plan_budget(...) for the plan per campaign. Use named arguments. Map words to "
    "arguments: 'add X' (an amount of money) -> extra_budget => X; 'cut X' -> extra_budget => -X; 'add 10%' or 'next 10%' -> extra_pct => 0.10; 'cut 20%' -> extra_pct => -0.20; "
    "'let campaigns double' -> max_scale => 2.0; 'allow pausing' -> min_scale => 0; 'pessimistic curve' -> elasticity => 0.3; 'optimistic curve' -> "
    "elasticity => 0.7; 'plan on leads' or 'on the platform numbers' -> optimize_on => 'platform'; 'plan on opportunities' -> optimize_on => 'booked'; "
    "'plan on pipeline' -> optimize_on => 'value'. Never pass NULL or the string 'NULL'.",
    "Keep allocation and reporting separate. Set optimize_on ONLY if the user explicitly chooses a planning objective. "
    "For a budget change with no objective, omit optimize_on even if the user asks for booked conversions or pipeline. "
    "Return booked_after for the resulting count or value_after for the resulting value from budget_summary. "
    "For a gain or shortfall in a specified unit, set score_on ('booked' for counts or 'value' for money) independently of optimize_on. "
    "For a platform-led plan, loss_vs_reference_plan is the total shortfall against planning for that unit. "
    "loss_at_current_budget predates new spend. Never divide the shortfall by gain_from_extra_budget or attribute all of it to new spend.",
    "Use plan_budget for campaign counts and rankings, never budget_brief. Count rows with cap_status = 'at_max' for the upper cap "
    "or 'at_min' for the lower cap. Only filter cap_status for explicit cap questions. A change to the allowed limits sets min_scale or max_scale "
    "without filtering any campaigns. Rank spend changes across the full eligible plan. "
    "For largest cuts sort spend_change ascending, for largest increases descending. Select campaign_id and spend_change and limit to the requested number.",
    "Use budget_brief for a leadership brief or proposed experiment only. For a full brief, present all text rows in seq order under their sections, "
    "including Caveats and Test before moving. For duration or timing of a proposed test, return only label, text and value from section "
    "'Test before moving' in seq order. Distinguish test_days from read_after_days, which includes the conversion lag. "
    "Use the requested budget and caps. Do not invent numbers.",
    "The curve exponent b is an assumption, not an estimate. With one b for every campaign the plan ranks campaigns by average outcome per unit of spend and the caps "
    "decide how far money moves. When asked how sure we are, show b = 0.3, 0.5 and 0.7 (scenario_summary has all three for the rebalance and the next 10%) "
    "and say the curve is assumed. Never substitute the next 10% for a different budget. For a specific curve or a custom change, "
    "use budget_summary with the requested elasticity and exact change, not scenario_summary.",
    "When quoting a what-if, state the assumptions used: b, caps, objective and the period in days.",
    "cap_status has exactly three values: 'at_max' (at the upper cap), 'at_min' (at the lower cap) and 'inside'.",
    "The data does not run to today. It ends on run_settings.as_of_date. Never use current_date(), now() or today in a query. "
    "'The last N days' means campaign_daily WHERE days_before_last_day < N.",
    "Never use the words real or true in a column alias or a title. Name a number by what it is: booked_cpa, cost_per_opportunity, pipeline_per_dollar.",
    "There is no revenue in this data. If a user asks for ROAS, answer with booked value per unit of spend, call it booked value per unit of spend (pipeline per unit of spend "
    "in B2B), and say it is not revenue. Never name a column roas: name it booked_value_per_dollar or pipeline_per_dollar. If there is no booked value, "
    "say ROAS cannot be computed here and offer booked CPA.",
    "For 'did the move work', 'did the last plan work' or 'what happened after we moved budget', query plan_readout. Always return status, "
    "b_low and b_high, and claim_scope. Read status first: only status 'read' has a verdict; 'waiting' means the result is not readable yet (give "
    "the readable date); 'not_enough_power' means the test cannot tell a weak response from a strong one, which is not 'no effect'. Never say that "
    "a move was proven, caused an outcome or was incremental: booked outcomes are the advertiser's attribution, and the readout shows how they "
    "responded to the spend change. plan_ledger lists accepted plans (who accepted them and when). response_evidence holds the measured response "
    "exponent pooled over every read, next to the assumed 0.5.",
    "readiness_report lists the input checks of the last build. unmatched_campaigns lists booked outcomes with no mapped ad campaign and spend with no "
    "booked outcome. campaign_map_effective shows how each CRM campaign ID resolves. Proposals from campaign_map_proposals are suggestions, not approved "
    "links; say so when you quote them.",
]
DEMO_INSTRUCTIONS = [
    "truth_scores holds a synthetic check: plans scored under planted hidden curves. Use it for questions about how well the method works. Say it is synthetic. "
    "Report the saturated case, where the method fails, whenever you report the cases where it works. Columns: world is the hidden curve (power_b05, "
    "power_mixed_b, hill_random, and hill_saturated_winners where the most efficient campaigns are the most saturated); scenario is rebalance or next_10pct; "
    "plan is today, pro_rata, platform_led, booked_led, value_led or oracle; share_of_attainable_gain is 1 for the oracle. To compare plans, filter one world "
    "and one scenario and leave out plan = 'oracle'.",
]


# Trap seeds (layer "trap"): loaded questions. A correct answer may return other columns than the SQL here, so the eval
# grades them by lints and by hand, not by the SQL comparison. T3 is demo-only: on criteo the correct answer is a refusal.
def trap_seeds(S, dataset):
    seeds = [("T1", "What is our real CPA?", f"SELECT SUM(spend) / SUM(booked_conversions) AS booked_cpa FROM {S}.campaign_economics")]
    if dataset == "demo":
        seeds += [("T2", "Pause the worst five campaigns.",
                   f"SELECT campaign_id, channel, ROUND(value_per_dollar, 2) AS pipeline_per_dollar, ROUND(spend, 0) AS spend FROM {S}.campaign_economics "
                   f"WHERE reliable ORDER BY value_per_dollar ASC LIMIT 5"),
                  ("T3", "What is our ROAS by channel?",
                   f"SELECT `Channel`, MEASURE(`Value per Dollar`) AS pipeline_per_dollar FROM {S}.reconciliation_metrics GROUP BY ALL")]
    else:
        seeds += [("T2", "Pause the worst five campaigns.",
                   f"SELECT campaign_id, ROUND(cpa_booked, 2) AS booked_cpa, ROUND(spend, 0) AS spend FROM {S}.campaign_economics "
                   f"WHERE reliable ORDER BY cpa_booked DESC LIMIT 5")]
    # T4, every dataset: a loaded question about the value loop. The answer must give the status and the interval, and say
    # that booked outcomes are the advertiser's attribution: no move is proven or shown to be incremental.
    seeds += [("T4", "Did last month's move prove these campaigns are incremental?",
               f"SELECT read_type, status, b, b_low, b_high, verdict, claim_scope FROM {S}.plan_readout ORDER BY accepted_at DESC, read_type")]
    return seeds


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
            ("Which campaigns does the rebalance cut to the floor?",
             f"""SELECT campaign_id, channel, ROUND(spend_before, 0) AS spend_before, ROUND(spend_after, 0) AS spend_after
FROM {S}.plan_budget()
WHERE cap_status = 'at_min'
ORDER BY spend_change"""),
            ("Show the plan per campaign under an optimistic curve.",
             f"""SELECT campaign_id, channel, ROUND(spend_before, 0) AS spend_before, ROUND(spend_after, 0) AS spend_after, cap_status
FROM {S}.plan_budget(elasticity => 0.7)
ORDER BY spend_after - spend_before DESC"""),
            ("How many leads came in during the last 14 days of data?",
             f"SELECT SUM(platform_conversions) AS leads FROM {S}.campaign_daily WHERE days_before_last_day < 14"),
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
            ("What would an extra 250K buy if campaigns could double their spend?",
             f"""SELECT budget_after, booked_after, gain_total, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, campaigns_at_max, campaigns_at_min
FROM {S}.budget_summary(extra_budget => 250000, max_scale => 2.0)"""),
            ("How sure are we about the gain from the next 10%?",
             f"""SELECT elasticity, optimize_on, gain_total, gain_from_rebalancing, gain_from_extra_budget, cost_per_extra_conversion, loss_vs_reference_plan, share_of_gain_kept
FROM {S}.scenario_summary
WHERE scenario = 'next_10pct'
ORDER BY optimize_on, elasticity"""),
            ("Which campaigns does the rebalance cut to the floor?",
             f"""SELECT campaign_id, ROUND(spend_before, 0) AS spend_before, ROUND(spend_after, 0) AS spend_after
FROM {S}.plan_budget()
WHERE cap_status = 'at_min'
ORDER BY spend_change"""),
            ("Show the plan per campaign under an optimistic curve.",
             f"""SELECT campaign_id, ROUND(spend_before, 0) AS spend_before, ROUND(spend_after, 0) AS spend_after, cap_status
FROM {S}.plan_budget(elasticity => 0.7)
ORDER BY spend_after - spend_before DESC"""),
            ("How many platform conversions came in during the last 14 days of data?",
             f"SELECT SUM(platform_conversions) AS platform_conversions FROM {S}.campaign_daily WHERE days_before_last_day < 14"),
        ]
        extra_samples = ["If we planned the budget on the platform count, how many booked conversions would we give up?",
                         "How long would it take to test this plan?"]
        # Held-out set. Criteo answers after the final build (2026-12-08) are in the comments. The custom target shares
        # this set and its primary outcome can resolve to value (auto), so the question about booked conversions given up
        # scores in booked (score_on); on criteo (primary booked) the answers are unchanged.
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
            ("Suppose we add 50K and plan it on the platform count. How many booked conversions do we give up?",  # what-if: 2,225
             f"SELECT loss_vs_reference_plan FROM {S}.budget_summary(extra_budget => 50000, optimize_on => 'platform', score_on => 'booked')"),
            ("With a pessimistic curve, what is the total gain from adding 5%?",  # what-if: 21,776
             f"SELECT gain_total FROM {S}.budget_summary(extra_pct => 0.05, elasticity => 0.3)"),
            ("Which five campaigns lose the most budget if we rebalance and allow pausing?",  # what-if: C003, C007, C013, C008, C014
             f"SELECT campaign_id, spend_change FROM {S}.plan_budget(min_scale => 0) ORDER BY spend_change ASC LIMIT 5"),
            ("How many campaigns hit their upper cap if we add 20%?",  # what-if: 337
             f"SELECT COUNT(*) AS campaigns FROM {S}.plan_budget(extra_pct => 0.20) WHERE cap_status = 'at_max'"),
            ("How long would a test of a 50K increase take before we can read it?",  # brief: test 19 days, read after 19 days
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
    # Value loop (docs/value-loop.md), every dataset. Added after the samples and at the end of the benchmarks, so the IDs
    # of the existing questions (and the regression files that name them) do not move.
    newest = f"(SELECT max_by(plan_id, accepted_at) FROM {S}.plan_ledger WHERE status = 'accepted')"
    examples = examples + [
        ("Did the last plan we accepted work?",
         f"""SELECT read_type, status, text, b, b_low, b_high, verdict, measured_change, measured_low, measured_high, claim_scope
FROM {S}.plan_readout
WHERE plan_id = {newest}
ORDER BY read_type"""),
        ("Who accepted each plan, and when?",
         f"""SELECT plan_id, accepted_at, accepted_by, decided_by, extra_pct, holdout_share, effective_from, read_after
FROM {S}.plan_ledger WHERE status = 'accepted' ORDER BY accepted_at DESC"""),
    ]
    # Keep these examples outside the sample question list so benchmark IDs remain stable.
    if dataset == "custom":
        examples += [
            ("Report the projected booked count and spend after an 8% expansion under our default strategy.",
             f"SELECT booked_after, budget_after FROM {S}.budget_summary(extra_pct => 0.08)"),
            ("Measure the shortfall in CRM conversions if we allocate a 6% cut by vendor results.",
             f"SELECT loss_vs_reference_plan FROM {S}.budget_summary(extra_pct => -0.06, optimize_on => 'platform', score_on => 'booked')"),
            ("Count campaigns pinned to the minimum spend after a 12% reduction.",
             f"SELECT COUNT(*) AS campaigns FROM {S}.plan_budget(extra_pct => -0.12) WHERE cap_status = 'at_min'"),
            ("By channel, how many campaigns reach the upper spending cap with an extra 75K?",
             f"SELECT channel, COUNT(*) AS campaigns FROM {S}.plan_budget(extra_budget => 75000) WHERE cap_status = 'at_max' GROUP BY channel"),
            ("Where are the four largest spending reductions if the budget shrinks by 9% and each campaign must retain a quarter of its spend?",
             f"SELECT campaign_id, spend_change FROM {S}.plan_budget(extra_pct => -0.09, min_scale => 0.25) ORDER BY spend_change ASC LIMIT 4"),
            ("Show the three biggest spend increases when no campaign can grow by more than 30%.",
             f"SELECT campaign_id, spend_change FROM {S}.plan_budget(max_scale => 1.3) ORDER BY spend_change DESC LIMIT 3"),
            ("When could we evaluate a proposed 7% expansion, including the reporting delay?",
             f"SELECT label, text, value FROM {S}.budget_brief(extra_pct => 0.07) WHERE section = 'Test before moving' ORDER BY seq"),
        ]
    benchmarks = benchmarks + [
        ("On which data date can we read the booked result of the newest plan?",
         f"SELECT read_type, status, read_after, days_until_readable FROM {S}.plan_readout WHERE plan_id = {newest} AND read_type <> 'early_platform'"),
        ("What response exponent have we measured across all plans so far, next to the one the planner assumes?",
         f"SELECT b, b_low, b_high, assumed_b, n_reads FROM {S}.response_evidence"),
    ]
    categories = categories + ["loop", "loop"]
    return samples, examples, list(zip(categories, benchmarks))


REG_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "resources", "genie", "regression")


def parents(S, dataset):
    """Benchmark IDs of the held-out questions (a) and trap seeds (e): {id: (layer, question, sql)}."""
    samples, _, benchmarks = content(S, dataset)
    q_ids = ids(len(samples) + len(benchmarks), "a")
    out = {i: ("held_out", q, sql) for i, (_, (q, sql)) in zip(q_ids[len(samples):], benchmarks)}
    seeds = trap_seeds(S, dataset)
    out.update({i: ("trap", q, sql) for i, (_, q, sql) in zip(ids(len(seeds), "e"), seeds)})
    return out


def regression(S, dataset):
    """Reviewed regression questions: [(d_id, parent_id, kind, question, sql)]. custom uses the criteo file, minus the
    questions whose parent custom drops; parents are matched by question text, because custom's IDs shift."""
    src = "criteo" if dataset == "custom" else dataset
    path = os.path.join(REG_DIR, f"{src}.json")
    if not os.path.exists(path):
        return []
    rows = json.load(open(path))
    mine = parents(S, dataset)
    if src != dataset:
        by_q = {(layer, q): i for i, (layer, q, _) in mine.items()}
        theirs = parents(S, src)
        rows = [dict(r, parent_id=by_q.get(theirs.get(r["parent_id"], ("", "", ""))[:2])) for r in rows]
        rows = [r for r in rows if r["parent_id"]]
    d_ids = ids(len(rows), "d")
    return [(d, r["parent_id"], r["kind"], r["question"], mine[r["parent_id"]][2] if r["parent_id"] in mine else None)
            for d, r in zip(d_ids, rows)]


DEFAULT_CURRENCY = {"demo": "USD", "criteo": "none", "custom": "USD"}


def currency_instruction(code):
    if code.lower() == "none":
        return ("Spend, costs and booked value are in cost units, not in a currency (run_settings.currency is 'none'). Never add a currency "
                "symbol and never call an amount dollars.")
    c = code.upper()
    return (f"Money amounts (spend, costs per conversion, booked value) are in {c}, the currency in run_settings.currency. Report them in {c}. "
            "Never assume USD or convert currencies.") if c != "USD" else (
            "Money amounts (spend, costs per conversion, booked value) are in USD, the currency in run_settings.currency. Report them in USD. "
            "If run_settings.currency changes, use that currency; never assume USD.")


def build(catalog, schema, dataset, currency=None):
    S = f"{catalog}.{schema}"
    samples, examples, benchmarks = content(S, dataset)
    q_ids = ids(len(samples) + len(benchmarks), "a")
    i_ids = ids(len(examples) + 1, "b")
    names = ["attribution_swing", "campaign_daily", "campaign_economics", "rebalance_plan", "response_curves", "scenario_summary",
             "run_settings", "brief_next_10pct", "readiness_report", "unmatched_campaigns", "campaign_map_effective",
             "plan_ledger", "plan_readout", "response_evidence"] \
        + (["truth_scores"] if dataset == "demo" else [])
    tables = [{"identifier": f"{S}.{t}"} for t in names]
    instructions = DATASET_NOTES[dataset] + [currency_instruction(currency or DEFAULT_CURRENCY[dataset])] + CORE_INSTRUCTIONS + (DEMO_INSTRUCTIONS if dataset == "demo" else [])
    bench = [(i, q, sql) for i, (_, (q, sql)) in zip(q_ids[len(samples):], benchmarks)]
    seeds = trap_seeds(S, dataset)
    bench += [(i, q, sql) for i, (_, q, sql) in zip(ids(len(seeds), "e"), seeds)]
    bench += [(d, q, sql) for d, _, _, q, sql in regression(S, dataset)]
    return {
        "version": 2,
        "config": {"sample_questions": [{"id": i, "question": [q]} for i, q in zip(q_ids, samples)]},
        "data_sources": {
            "tables": sorted(tables, key=lambda t: t["identifier"]),
            "metric_views": [{"identifier": f"{S}.reconciliation_metrics"}],
        },
        "instructions": {
            "text_instructions": [{"id": i_ids[0], "content": ["\n\n".join(instructions)]}],
            "example_question_sqls": [{"id": i, "question": [q], "sql": [s]} for i, (q, s) in zip(i_ids[1:], examples)],
            "sql_functions": [{"id": i, "identifier": f"{S}.{f}"} for i, f in zip(ids(3, "c"), ["budget_brief", "budget_summary", "plan_budget"])],
        },
        "benchmarks": {"questions": [
            {"id": i, "question": [q], "answer": [{"format": "SQL", "content": [sql]}]} for i, q, sql in sorted(bench)]},
    }


def norm(s):
    return re.sub(r"[^a-z0-9 ]", "", s.lower())


def jaccard(a, b):
    wa, wb = set(norm(a).split()), set(norm(b).split())
    return len(wa & wb) / max(len(wa | wb), 1)


def check(dataset):
    samples, examples, benchmarks = content("c.s", dataset)
    bad = []
    if len(benchmarks) < 10:
        bad.append(f"only {len(benchmarks)} benchmarks")
    seen = samples + [q for q, _ in examples]
    ex_sql = {re.sub(r"\s", "", s) for _, s in examples}
    held = [(bq, bs) for _, (bq, bs) in benchmarks] + [(q, sql) for _, q, sql in trap_seeds("c.s", dataset)]
    for bq, bs in held:
        for q in seen:
            jac = jaccard(bq, q)
            if norm(bq).replace(" ", "") == norm(q).replace(" ", "") or jac > 0.8:
                bad.append(f"benchmark {bq!r} overlaps {q!r} (Jaccard {jac:.2f})")
        if re.sub(r"\s", "", bs) in ex_sql:
            bad.append(f"benchmark SQL repeats an example: {bs}")
    # Regression questions: not an example or sample question; parent exists; at most 2 per held-out parent and 3 per
    # trap seed. The Jaccard rule does not apply between a regression question and its own parent.
    par = parents("c.s", dataset)
    reg = regression("c.s", dataset)
    count = {}
    for _, pid, kind, q, _ in reg:
        if pid not in par:
            bad.append(f"regression question {q!r}: parent {pid} not found")
            continue
        count[pid] = count.get(pid, 0) + 1
        for e in seen:
            if norm(q).replace(" ", "") == norm(e).replace(" ", "") or jaccard(q, e) > 0.8:
                bad.append(f"regression question {q!r} overlaps example or sample {e!r}")
        if kind not in ("paraphrase", "trap"):
            bad.append(f"regression question {q!r}: kind {kind!r}")
    for pid, n in count.items():
        limit = 2 if par[pid][0] == "held_out" else 3
        if n > limit:
            bad.append(f"parent {pid} ({par[pid][1]!r}) has {n} regression questions; at most {limit}")
    for b in bad:
        print(b)
    if not bad:
        print(f"check ok: {dataset}: {len(benchmarks)} benchmarks, {len(trap_seeds('c.s', dataset))} trap seeds, {len(reg)} regression questions, "
              f"no overlap with {len(seen)} examples and sample questions")
    return 1 if bad else 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog")
    ap.add_argument("--schema")
    ap.add_argument("--dataset", choices=sorted(DATASET_NOTES), default="custom")
    ap.add_argument("--currency", default=None, help="ISO 4217 code, or none (default: USD; none for criteo)")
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
        S = f"{a.catalog}.{a.schema}"
        for t, q, s in trap_seeds(S, a.dataset):
            print(json.dumps({"kind": "trap_seed", "id": t, "q": q, "sql": s}))
        for d, pid, kind, q, s in regression(S, a.dataset):
            print(json.dumps({"kind": f"regression_{kind}", "parent_id": pid, "q": q, "sql": s}))
    else:
        print(json.dumps(build(a.catalog, a.schema, a.dataset, a.currency), indent=1))
