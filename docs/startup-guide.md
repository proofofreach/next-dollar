# How a 50-person startup can use Next Dollar

Use Next Dollar for one recurring decision. **Which campaign, if any, should get the next dollar of an existing ad budget?** Give the media buyer authority to recommend one change. Ask sales to verify lead quality and finance to set the spending limit. One person can own multiple roles.

Next Dollar runs inside Databricks. The [offline example](budget-review.html) works without a workspace. Both the example and the demo use sample data. The project never changes an ad account.

## Try it in ten minutes

Open [00_START_HERE](../00_START_HERE.py) in a [Databricks Git folder](no-cli.md) and choose **Run all**. Select **Open Budget review** after the build finishes.

1. Open **Channels** in the synthetic B2B dashboard, or run [the channel query](#sql-for-the-weekly-review). Content Syndication has the cheapest reported lead at **$58.52**. Each sales-accepted opportunity costs **$2,955**, compared with **$1,338** for Paid Search. Ask sales which leads became real deals.
2. Open **Budget review**. Compare holding spend with **Smaller moves** (±10% per eligible campaign) and the full plan (±50%). Check how much spend the planner covers. Use **SQL evidence** to inspect the calculation.
3. Open the sample review in the notebook and try the full plan at 41% and 40%. In this demo, the decision flips. The slider controls how much of the expected gain from increases comes through while losses from cuts stay fixed. It says nothing about the probability of success.

## A $60,000 monthly decision

This separate, fictional B2B software company spends $60,000 every 30 days. The table covers **90 days of spend** for which leads have had time to become opportunities. Each channel has one campaign to make eligibility easy to see.

| Channel | Spend | Leads | Cost per lead | Accepted opportunities | Cost per opportunity | Eligible |
|---|---:|---:|---:|---:|---:|---|
| Non-brand search | $90,000 | 900 | $100 | 90 | $1,000 | Yes |
| LinkedIn | $54,000 | 900 | $60 | 36 | $1,500 | Yes |
| Meta | $27,000 | 1,350 | $20 | 9 | $3,000 | No |
| Review sites | $9,000 | 90 | $100 | 18 | $500 | No |

**Investigate Meta first.** It buys leads at one-fifth of search's cost, yet each opportunity costs three times as much. Pull ten recent mature leads with sales. Check duplicates, lost campaign IDs, poor fit and missed follow-ups. Fix tracking or routing before judging the channel. Review sites look attractive, but 18 opportunities give little evidence about what happens at higher spend.

**Check whether the apparently better channel actually wins.** Say finance allows $6,000 in media spend per new customer. At a 20% opportunity win rate, that gives a $1,200 target per accepted opportunity. Use mature sales cohorts and comparable customer margins. If LinkedIn wins 30% and search wins 15%, the implied media cost per customer is $5,000 on LinkedIn and $6,667 on search. **That reverses the ranking.** Keep the money in place until sales checks this. The planner does not enforce your acquisition target.

**Decide what can move.** The planner needs positive spend and at least 30 booked conversions **per campaign**. Here it covers $144,000 of $180,000, or 80% of spend. Only two campaigns qualify. The built-in staged test cannot produce a verdict on this portfolio.

If win rates and margins are comparable, search can absorb more demand, and tracking checks out, the buyer could try this **manual, one-month pilot**. Move $1,000 from LinkedIn to non-brand search. Monthly limits become $17,000 and $31,000 respectively. Leave Meta at $9,000 and review sites at $3,000. Total spend stays at $60,000. This is an example decision, separate from the software's plan.

- Before launch, record the baseline for the two campaigns combined ($144,000 ÷ 126 = $1,143 per opportunity), the $1,200 ceiling, and the date to restore the original limits. Keep bidding, targeting and creative stable where possible.
- During the month, watch actual spend and tracking. Pause the pilot if the total cap is at risk or attribution breaks. Restore the limits at the agreed end date.
- Review the full month after the conversion lag. With a 45-day lag, that is about 75 days from launch. Compare combined cost per opportunity, opportunity volume and sales quality. A worse result or sparse data means hold. A better result supports further testing. Seasonality and demand can still explain the change.

## Set up your own data

**Start with exports if you do not already use Databricks.** Recreate the table above with ad reports and CRM data. If the team cannot reconcile spend or identify a decision it would change, resolve that first. For company use, choose a workspace approved for commercial data. [Databricks limits Free Edition to non-commercial use](https://docs.databricks.com/aws/en/getting-started/free-edition-limitations).

1. **Sales and growth** agree on one outcome, such as a unique new-business opportunity accepted by sales. Keep losses in the historical count if they reached that stage. Count each opportunity once, or divide its credit so it sums to one. Keep brand search, retargeting, renewals and locked commitments separate from the acquisition budget.
2. **The data owner** loads three daily datasets into Databricks. The project expects existing tables or views. Use a common time zone, one currency and unique campaign IDs across ad accounts. Start with 90 mature days plus the measured conversion lag. For a 45-day lag, load 135 days. Refresh older cohorts as CRM records change.

   | View | What it contains |
   |---|---|
   | `input_spend` | Campaign, channel, date and media spend |
   | `input_platform_conversions` | Campaign, event date, platform result count and optional value |
   | `input_booked_conversions` | CRM campaign, originating lead or click date, accepted opportunity count and optional value |

3. **The data owner** follows the [installation prerequisites](../README.md#your-own-data-in-3-steps) and runs the command below from the checkout. This example explicitly optimizes counts and assumes a measured 45-day lag. Change the lag to match your business. Use the same flags on subsequent installs.

   ```bash
   scripts/install.sh custom --schema growth_budget --var primary_outcome=booked --var maturity_days=45
   ```

   On an empty schema, exit 2 directs you to **Company setup**. In steps 2–4, connect the [input views](input-contract.md), review the checks and approve correct [campaign links](mapping.md). Rerun the command. Use an agreed rolling window in the source views so historical campaigns do not receive new budget. Preserve any baseline and evaluation dates needed for active tests.

4. **Finance and sales** compare spend with ad statements and booked counts with a trusted CRM report for the same cohorts. Supply `readiness_reference` to automate the CRM comparison. Without it, the project skips that check. The [default checks](readiness.md) require 28 mature spend days, 90% date coverage and 80% of booked outcomes mapped. The CRM tolerance is 2% when supplied. Missing days count as zero. A passing build can still have wrong links. Hold if missing data could reverse the decision.

## Run a 20-minute weekly review

| Time | Owner | Decision |
|---|---|---|
| 5 min | Data owner | Check the last successful refresh, dates, unmatched outcomes and excluded spend. Resolve unexplained gaps before proposing a change. |
| 5 min | Buyer and sales | Find the largest disagreement between platform and CRM results. Inspect actual opportunities and compare win rates by segment. |
| 5 min | Buyer | Compare hold, smaller moves and full plan. Check capacity, campaign status, contract limits and the downside if extra spend produces little. |
| 5 min | Growth lead | Choose hold, fix data or run one bounded test. Name an owner and a review date. Keep an active test stable. |

Copy one line into the team decision log each week.

> Date · owner · spend covered · issue · action and amount · baseline · spending limit · stop rule · review date · mature result · next decision

**Once a month**, check paid spend per won customer, wins and gross profit by mature cohort with finance. Track verified billing corrections and reporting hours saved separately. Subtract data, compute and staff costs when deciding whether to keep the process. Money shifted between channels is still spent. Pipeline is potential business. Only claim incremental customers or profit with a credible control measuring total business outcomes.

## When the built-in test makes sense

Only the fixed-budget default ±50% plan connects to **Company setup → Step 6**. Use it only if you would run that plan. Smaller moves and custom pilots stay outside the acceptance log. The model assumes a common response curve, so a saturated campaign can make even a promising plan lose value.

With **stage half as a test**, check the staged daily net spend before acceptance. Half the campaigns by count can represent much more than half the dollars. Apply only the assigned changes manually. Keep the comparison campaigns unchanged. Rebuild and open **Test results** after 28 evaluation days plus the conversion lag.

A readout needs at least eight qualifying campaigns, with both groups represented for raises and cuts. Moves must be at least 5%, with at least 30 baseline and five evaluation conversions per campaign. Even then the result can be inconclusive. The [readout](value-loop.md) estimates the pooled response of attributed conversion counts. It cannot tell you which individual campaign caused extra sales.

## SQL for the weekly review

Select the installed catalog and schema in the Databricks SQL editor. Both queries are read-only. The first covers all campaigns in the mature period, including those excluded from the plan. A missing ratio means the denominator is zero or unavailable. Check the meaning of platform results before comparing channels.

```sql
select channel,
       round(sum(spend), 2) as spend,
       round(try_divide(sum(spend), sum(platform_conversions)), 2) as cost_per_platform_result,
       round(sum(booked_conversions), 1) as booked,
       round(try_divide(sum(spend), sum(booked_conversions)), 2) as cost_per_booked,
       round(try_divide(sum(booked_value), sum(spend)), 2) as booked_value_per_dollar,
       count_if(reliable) as eligible_campaigns,
       round(100 * try_divide(sum(if(reliable, spend, 0)), sum(spend)), 1) as pct_spend_eligible
from campaign_economics
group by channel
order by spend desc;
```

The second query shows how the ±10% comparison redistributes eligible spend. Inspect gross increases and cuts because a small net change can hide large moves within a channel. These amounts cover the **whole mature period**. Check current daily limits in the ad platforms before making changes.

```sql
with moves as (
  select campaign_id, channel, spend_before,
         round(spend_after - spend_before, 2) as change_in_period
  from plan_budget(extra_pct => 0.0, min_scale => 0.9, max_scale => 1.1)
)
select channel,
       round(sum(spend_before), 2) as eligible_spend,
       round(sum(greatest(change_in_period, 0)), 2) as raises,
       round(sum(greatest(-change_in_period, 0)), 2) as cuts,
       round(sum(change_in_period), 2) as net_change
from moves
group by channel
order by net_change desc;
```
