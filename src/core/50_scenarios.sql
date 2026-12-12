-- Reference scenarios for the dashboard, computed by the same functions Genie calls (one implementation).
-- "Next 10%" = add 10% of current spend. b = 0.3 / 0.5 / 0.7 bracket the assumption.
-- optimize_on 'primary' resolves to run_settings.primary_outcome. When the primary outcome is booked, the 'booked'
-- rows would repeat the primary rows, so they are skipped (12 rows); when it is value all 18 rows are kept.
-- All 18 summaries come from one budget_summary_many call, so plans that share b and objective share one grid.
-- scenario_id: 0-8 rebalance, 9-17 next_10pct; b = 0.3, 0.5, 0.7 in blocks of three; objective primary, platform, booked.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table scenario_summary
comment 'Reference what-ifs from budget_summary: rebalance (same budget) and next_10pct (+10% of current spend), planned on the primary outcome, on booked conversions and on the platform count, at b = 0.3, 0.5, 0.7. Default caps 50-150%. Scored on the primary outcome. 18 rows when the primary outcome is value, 12 when it is booked.'
as
select case when s.scenario_id < 9 then 'rebalance' else 'next_10pct' end as scenario,
       element_at(array(0.3d, 0.5d, 0.7d), cast(s.scenario_id div 3 as int) % 3 + 1) as elasticity,
       s.* except (scenario_id)
from budget_summary_many(transform(sequence(0, 17), i -> named_struct(
  'scenario_id', i, 'extra_budget', 0d, 'elasticity', element_at(array(0.3d, 0.5d, 0.7d), cast(i div 3 as int) % 3 + 1),
  'max_scale', 1.5d, 'min_scale', 0.5d, 'optimize_on', element_at(array('primary', 'platform', 'booked'), i % 3 + 1),
  'extra_pct', case when i >= 9 then 0.10d end, 'score_on', cast(null as string)))) s
where not ((select primary_outcome from run_settings) = 'booked' and s.scenario_id % 3 = 2);

create or replace table rebalance_plan
comment 'Per-campaign rebalance of the current budget at b = 0.5, default caps, planned on the primary outcome in run_settings.'
as
select * from plan_budget(0, 0.5, 1.5, 0.5);

create or replace table brief_next_10pct
comment 'Decision brief for adding 10%, primary objective, default caps. Stored for the dashboard.'
as
select * from budget_brief(extra_pct => 0.10);
