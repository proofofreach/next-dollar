-- Claims test, criteo: every Criteo number that docs/how-it-works.md (case study), docs/findings.md, docs/data-notes.md and the memo quote.
-- Each row compares a table value with the literal the docs quote. If a doc number changes, change it here too.
-- Tolerances: counts 2; shares 0.005; dollars per conversion 0.01; percent losses 0.05 points;
-- dollar amounts quoted in $K: 500.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

with e as (select * from campaign_economics),
r as (select * from e where reliable),
sw as (select * from attribution_swing),
rc as (select * from response_curves),
ss as (select * from scenario_summary),
p10 as (select * from plan_budget(extra_pct => 0.10)),
claims as (
  select 'campaigns' as claim, cast((select count(*) from e) as double) as measured, cast(675 as double) as quoted, cast(0 as double) as tol
  union all select 'reliable campaigns', (select count(*) from r), 487, 0
  union all select 'campaigns too small to plan on', (select count(*) from e where not reliable), 188, 0
  union all select 'days with spend', (select period_days from run_settings), 31, 0
  union all select 'C008 platform CPA', (select cpa_platform from e where campaign_id = 'C008'), 3.09, 0.01
  union all select 'C008 booked CPA', (select cpa_booked from e where campaign_id = 'C008'), 12.31, 0.01
  union all select 'spend, all campaigns ($)', (select sum(spend) from e), 1000000, 2
  union all select 'spend, reliable campaigns ($K)', (select sum(spend) / 1000 from r), 941, 0.5
  union all select 'platform (post-click) conversions', (select sum(platform_conversions) from e), 435810, 2
  union all select 'booked (credited) conversions', (select sum(booked_conversions) from e), 236331, 2
  union all select 'booked share, all', (select sum(booked_conversions) / sum(platform_conversions) from e), 0.54, 0.005
  union all select 'booked conversions today, reliable (budget_summary)', (select booked_before from budget_summary()), 233130, 2
  union all select 'average booked CPA, reliable', (select sum(spend) / sum(booked_conversions) from r), 4.04, 0.01
  union all select 'booked share p10, all 675', (select percentile_cont(0.1) within group (order by booked_share) from e), 0.25, 0.005
  union all select 'booked share p90, all 675', (select percentile_cont(0.9) within group (order by booked_share) from e), 0.77, 0.005
  union all select 'booked share p10, reliable', (select percentile_cont(0.1) within group (order by booked_share) from r), 0.30, 0.005
  union all select 'booked share median, reliable', (select percentile_cont(0.5) within group (order by booked_share) from r), 0.52, 0.005
  union all select 'booked share p90, reliable', (select percentile_cont(0.9) within group (order by booked_share) from r), 0.79, 0.005
  union all select 'campaigns that look better in platform report', (select count(*) from sw where quartile_shift > 0), 75, 0
  union all select 'spend of campaigns that look better ($K)', (select sum(spend) / 1000 from sw where quartile_shift > 0), 197, 0.5
  union all select 'campaigns that look worse in platform report', (select count(*) from sw where quartile_shift < 0), 83, 0
  union all select 'spend of campaigns that look worse ($K)', (select sum(spend) / 1000 from sw where quartile_shift < 0), 161, 0.5
  union all select 'campaigns that change CPA quartile', (select count(*) from sw where quartile_shift <> 0), 158, 0
  union all select 'campaigns that move two or more quartiles', (select count(*) from sw where abs(quartile_shift) >= 2), 12, 0
  union all select 'CPA correlation, platform vs booked, reliable', (select corr(cpa_platform, cpa_booked) from sw), 0.90, 0.005
  union all select 'response curves fitted', (select count_if(status = 'fitted') from rc where campaign_id in (select campaign_id from r)), 27, 0
  union all select 'response curves too noisy', (select count_if(status = 'too noisy') from rc where campaign_id in (select campaign_id from r)), 342, 0
  union all select 'response curves too few days', (select count_if(status = 'too few days') from rc where campaign_id in (select campaign_id from r)), 117, 0
  union all select 'next 10%, campaigns on a cap', (select count_if(cap_status <> 'inside') from p10), 385, 0
  union all select 'next 10%, campaigns at 150%', (select count_if(cap_status = 'at_max') from p10), 302, 0
  union all select 'next 10%, campaigns at 50%', (select count_if(cap_status = 'at_min') from p10), 83, 0
  union all select 'budget_summary(-150000) booked_after', (select booked_after from budget_summary(-150000)), 258479, 2
  union all select 'next 10% b=0.5, booked-led total', (select reference_after from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 273894, 2
  union all select 'next 10% b=0.5, platform-led total', (select booked_after from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 271877, 2
  union all select 'next 10% b=0.5, platform-led loss', (select loss_vs_reference_plan from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 2017, 2
  union all select 'next 10% b=0.5, platform-led loss (%)', (select 100 * loss_pct_of_reference from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 0.7, 0.05
  union all select 'next 10% b=0.3, platform-led loss (%)', (select 100 * loss_pct_of_reference from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.3), 0.5, 0.05
  union all select 'next 10% b=0.7, platform-led loss (%)', (select 100 * loss_pct_of_reference from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.7), 1.0, 0.05
  union all select 'next 10%, platform-led share of gain kept, lowest b', (select min(share_of_gain_kept) from ss where scenario = 'next_10pct' and optimize_on = 'platform'), 0.95, 0.005
  union all select 'next 10%, platform-led share of gain kept, highest b', (select max(share_of_gain_kept) from ss where scenario = 'next_10pct' and optimize_on = 'platform'), 0.95, 0.005
  union all select 'b=0.5, platform-led loss at current budget', (select loss_at_current_budget from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 2466, 2
  union all select 'b=0.5, loss from the extra 10% is not positive (1 = yes)', (select cast(loss_from_extra_budget <= 0 as int) from ss where scenario = 'next_10pct' and optimize_on = 'platform' and elasticity = 0.5), 1, 0
  union all select 'model price of next 10%, b=0.3', (select cost_per_extra_conversion from ss where scenario = 'next_10pct' and optimize_on = 'booked' and elasticity = 0.3), 31.29, 0.01
  union all select 'model price of next 10%, b=0.5', (select cost_per_extra_conversion from ss where scenario = 'next_10pct' and optimize_on = 'booked' and elasticity = 0.5), 18.95, 0.01
  union all select 'model price of next 10%, b=0.7', (select cost_per_extra_conversion from ss where scenario = 'next_10pct' and optimize_on = 'booked' and elasticity = 0.7), 13.63, 0.01
  union all select 'rebalance gain, b=0.3', (select gain_total from ss where scenario = 'rebalance' and optimize_on = 'booked' and elasticity = 0.3), 20197, 2
  union all select 'rebalance gain, b=0.5', (select gain_total from ss where scenario = 'rebalance' and optimize_on = 'booked' and elasticity = 0.5), 35799, 2
  union all select 'rebalance gain, b=0.7', (select gain_total from ss where scenario = 'rebalance' and optimize_on = 'booked' and elasticity = 0.7), 53328, 2
  union all select 'rebalance gain b=0.5 (% of today)', (select 100 * gain_total / booked_before from ss where scenario = 'rebalance' and optimize_on = 'booked' and elasticity = 0.5), 15, 0.5
)
select case when measured is null or abs(measured - quoted) > tol + 1e-9
            then raise_error(concat('claim does not match the table: ', claim, ': table ', measured, ', docs ', quoted))
            else concat('pass: ', claim, ': table ', round(measured, 4), ', docs ', quoted) end as claim_check
from claims
order by claim;
