-- Reference scenarios for the dashboard, computed by the same functions Genie calls (one implementation).
-- "Next 10%" = add 10% of current spend. b = 0.3 / 0.5 / 0.7 bracket the assumption.

create or replace table {{catalog}}.{{schema}}.scenario_summary
comment 'Reference what-ifs from budget_summary: rebalance (same budget) and next_10pct (+10% of current spend), each optimized on booked and on platform numbers, at b = 0.3, 0.5, 0.7. Default caps 50-150%.'
as
select 'rebalance' as scenario, 'booked' as optimized_on, 0.3 as elasticity, * from {{catalog}}.{{schema}}.budget_summary(0, 0.3, 1.5, 0.5, 'booked', NULL)
union all select 'next_10pct', 'booked', 0.3, * from {{catalog}}.{{schema}}.budget_summary(0, 0.3, 1.5, 0.5, 'booked', 0.1)
union all select 'next_10pct', 'platform', 0.3, * from {{catalog}}.{{schema}}.budget_summary(0, 0.3, 1.5, 0.5, 'platform', 0.1)
union all select 'rebalance' as scenario, 'booked' as optimized_on, 0.5 as elasticity, * from {{catalog}}.{{schema}}.budget_summary(0, 0.5, 1.5, 0.5, 'booked', NULL)
union all select 'next_10pct', 'booked', 0.5, * from {{catalog}}.{{schema}}.budget_summary(0, 0.5, 1.5, 0.5, 'booked', 0.1)
union all select 'next_10pct', 'platform', 0.5, * from {{catalog}}.{{schema}}.budget_summary(0, 0.5, 1.5, 0.5, 'platform', 0.1)
union all select 'rebalance' as scenario, 'booked' as optimized_on, 0.7 as elasticity, * from {{catalog}}.{{schema}}.budget_summary(0, 0.7, 1.5, 0.5, 'booked', NULL)
union all select 'next_10pct', 'booked', 0.7, * from {{catalog}}.{{schema}}.budget_summary(0, 0.7, 1.5, 0.5, 'booked', 0.1)
union all select 'next_10pct', 'platform', 0.7, * from {{catalog}}.{{schema}}.budget_summary(0, 0.7, 1.5, 0.5, 'platform', 0.1);

create or replace table {{catalog}}.{{schema}}.rebalance_plan
comment 'Per-campaign rebalance of the current budget at b = 0.5, default caps, optimized on booked conversions.'
as
select * from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'booked');
