-- Claims test, demo: every number the README demo story and the truth tables (README, docs/truth-scoring.md) quote.
-- Each row compares a table value with the literal the docs quote. If a doc number changes, change it here too.
-- Tolerances: counts 0.5%; dollars per unit 0.01; pipeline 0.1M; shares 0.005; percents 0.05 points.

with claims as (
  select 'campaigns' as claim, cast((select count(*) from {{catalog}}.{{schema}}.campaign_economics) as double) as measured, cast(80 as double) as quoted, cast(0 as double) as tol
  union all
  select 'reliable campaigns' as claim, cast((select count_if(reliable) from {{catalog}}.{{schema}}.campaign_economics) as double) as measured, cast(78 as double) as quoted, cast(0 as double) as tol
  union all
  select 'mature days' as claim, cast((select period_days from {{catalog}}.{{schema}}.run_settings) as double) as measured, cast(135 as double) as quoted, cast(0 as double) as tol
  union all
  select 'leads, mature window' as claim, cast((select sum(platform_conversions) from {{catalog}}.{{schema}}.campaign_economics) as double) as measured, cast(176906 as double) as quoted, cast(884.53 as double) as tol
  union all
  select 'SAOs, mature window' as claim, cast((select sum(booked_conversions) from {{catalog}}.{{schema}}.campaign_economics) as double) as measured, cast(13168 as double) as quoted, cast(65.84 as double) as tol
  union all
  select 'pipeline, mature window ($M)' as claim, cast((select sum(booked_value) / 1e6 from {{catalog}}.{{schema}}.campaign_economics) as double) as measured, cast(487.5 as double) as quoted, cast(0.1 as double) as tol
  union all
  select 'Content Syndication cost per lead' as claim, cast((select MEASURE(`CPA Platform`) from {{catalog}}.{{schema}}.reconciliation_metrics where `Channel` = 'Content Syndication') as double) as measured, cast(58.52 as double) as quoted, cast(0.01 as double) as tol
  union all
  select 'Content Syndication pipeline per dollar' as claim, cast((select MEASURE(`Value per Dollar`) from {{catalog}}.{{schema}}.reconciliation_metrics where `Channel` = 'Content Syndication') as double) as measured, cast(7.43 as double) as quoted, cast(0.01 as double) as tol
  union all
  select 'other channels, lowest pipeline per dollar' as claim, cast((select min(v) from (select `Channel` c, MEASURE(`Value per Dollar`) v from {{catalog}}.{{schema}}.reconciliation_metrics group by all) where c <> 'Content Syndication') as double) as measured, cast(16.83 as double) as quoted, cast(0.01 as double) as tol
  union all
  select 'other channels, highest pipeline per dollar' as claim, cast((select max(v) from (select `Channel` c, MEASURE(`Value per Dollar`) v from {{catalog}}.{{schema}}.reconciliation_metrics group by all)) as double) as measured, cast(40.76 as double) as quoted, cast(0.01 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.13 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners next_10pct platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.6 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 next_10pct platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.17 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 next_10pct platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-2.1 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 rebalance platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-1.1 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 rebalance platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-8.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random next_10pct platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.27 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random next_10pct platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-3.1 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners rebalance platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-3.72 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners rebalance platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-5.3 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random rebalance platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-1.26 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random rebalance platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-10.0 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b rebalance platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.82 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b rebalance platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-9.2 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct platform_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-0.1 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b next_10pct platform_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'platform_led' and assumed_b = 0.5) as double) as measured, cast(-1.5 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random rebalance booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.46 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random rebalance booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(3.6 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 rebalance booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.81 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 rebalance booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(6.5 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b rebalance booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.74 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b rebalance booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(8.3 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners rebalance booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(-1.28 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners rebalance booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(-1.8 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 next_10pct pro_rata' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(0.39 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 next_10pct pro_rata' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(4.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct pro_rata' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(0.34 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b next_10pct pro_rata' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(5.4 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random next_10pct pro_rata' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(0.4 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random next_10pct pro_rata' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(4.7 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct pro_rata' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(0.73 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners next_10pct pro_rata' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'pro_rata') as double) as measured, cast(3.6 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 next_10pct value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(1.0 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.49 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners next_10pct booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(2.4 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.43 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.94 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_b05 next_10pct booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.89 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 next_10pct booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(11.2 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.82 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b next_10pct booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(13.1 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random next_10pct value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.85 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_random next_10pct booked_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(0.74 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random next_10pct booked_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'booked_led' and assumed_b = 0.5) as double) as measured, cast(8.7 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b rebalance value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.87 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_saturated_winners rebalance value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(-1.7 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_random rebalance value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.77 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_mixed_b rebalance value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.85 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_b05 rebalance value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.99 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_random rebalance value_led b=0.7' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.7) as double) as measured, cast(0.7 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_saturated_winners rebalance value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(-1.05 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_b05 rebalance value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.99 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_random next_10pct value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(0.87 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random next_10pct value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(10.2 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(0.49 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners next_10pct value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(2.4 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 next_10pct value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(1.0 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 next_10pct value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(12.6 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_saturated_winners rebalance value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(-1.3 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners rebalance value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(-1.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b rebalance value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(0.86 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b rebalance value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(9.7 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(0.93 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b next_10pct value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(14.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share hill_random rebalance value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(0.76 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_random rebalance value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(6.0 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_b05 rebalance value_led b=0.5' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(1.0 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today power_b05 rebalance value_led b=0.5' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) as double) as measured, cast(8.1 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth share power_mixed_b next_10pct value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.93 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share power_b05 next_10pct value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(1.0 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_random next_10pct value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.88 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth share hill_saturated_winners next_10pct value_led b=0.3' as claim, cast((select share_of_attainable_gain from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.3) as double) as measured, cast(0.54 as double) as quoted, cast(0.005 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners rebalance oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'rebalance' and plan = 'oracle') as double) as measured, cast(1.4 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today power_b05 next_10pct oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'next_10pct' and plan = 'oracle') as double) as measured, cast(12.6 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b rebalance oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance' and plan = 'oracle') as double) as measured, cast(11.2 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today power_mixed_b next_10pct oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'next_10pct' and plan = 'oracle') as double) as measured, cast(15.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today power_b05 rebalance oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'power_b05' and scenario = 'rebalance' and plan = 'oracle') as double) as measured, cast(8.1 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today hill_saturated_winners next_10pct oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners' and scenario = 'next_10pct' and plan = 'oracle') as double) as measured, cast(4.9 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today hill_random next_10pct oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'next_10pct' and plan = 'oracle') as double) as measured, cast(11.8 as double) as quoted, cast(0.05 as double) as tol
  union all
  select 'truth pct vs today hill_random rebalance oracle' as claim, cast((select 100 * (outcome_plan / outcome_today - 1) from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and scenario = 'rebalance' and plan = 'oracle') as double) as measured, cast(7.9 as double) as quoted, cast(0.05 as double) as tol
)
select case when measured is null or abs(measured - quoted) > tol + 1e-9
            then raise_error(concat('claim does not match the table: ', claim, ': table ', measured, ', docs ', quoted))
            else concat('pass: ', claim, ': table ', round(measured, 4), ', docs ', quoted) end as claim_check
from claims
order by claim;
