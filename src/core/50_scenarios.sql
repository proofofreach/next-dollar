-- Reference scenarios for the dashboard, computed by the same functions Genie calls (one implementation).
-- "Next 10%" = add 10% of current spend. b = 0.3 / 0.5 / 0.7 bracket the assumption.
-- optimize_on 'primary' resolves to run_settings.primary_outcome. When the primary outcome is booked, the 'booked'
-- rows would repeat the primary rows, so they are skipped (12 rows); when it is value all 18 rows are kept.
-- One statement per row: a single query over all 18 summaries plans much more slowly.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table scenario_summary
comment 'Reference what-ifs from budget_summary: rebalance (same budget) and next_10pct (+10% of current spend), planned on the primary outcome, on booked conversions and on the platform count, at b = 0.3, 0.5, 0.7. Default caps 50-150%. Scored on the primary outcome. 18 rows when the primary outcome is value, 12 when it is booked.'
as
select 'rebalance' as scenario, cast(0.3 as double) as elasticity, * from budget_summary(elasticity => 0.3, optimize_on => 'primary');
insert into scenario_summary select 'rebalance', 0.3, * from budget_summary(elasticity => 0.3, optimize_on => 'platform');
insert into scenario_summary select 'rebalance', 0.3, * from budget_summary(elasticity => 0.3, optimize_on => 'booked') where {{primary_outcome}} <> 'booked';
insert into scenario_summary select 'rebalance', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'primary');
insert into scenario_summary select 'rebalance', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'platform');
insert into scenario_summary select 'rebalance', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'booked') where {{primary_outcome}} <> 'booked';
insert into scenario_summary select 'rebalance', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'primary');
insert into scenario_summary select 'rebalance', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'platform');
insert into scenario_summary select 'rebalance', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'booked') where {{primary_outcome}} <> 'booked';
insert into scenario_summary select 'next_10pct', 0.3, * from budget_summary(elasticity => 0.3, optimize_on => 'primary', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.3, * from budget_summary(elasticity => 0.3, optimize_on => 'platform', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.3, * from budget_summary(elasticity => 0.3, optimize_on => 'booked', extra_pct => 0.10) where {{primary_outcome}} <> 'booked';
insert into scenario_summary select 'next_10pct', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'primary', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'platform', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'booked', extra_pct => 0.10) where {{primary_outcome}} <> 'booked';
insert into scenario_summary select 'next_10pct', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'primary', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'platform', extra_pct => 0.10);
insert into scenario_summary select 'next_10pct', 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'booked', extra_pct => 0.10) where {{primary_outcome}} <> 'booked';

create or replace table rebalance_plan
comment 'Per-campaign rebalance of the current budget at b = 0.5, default caps, planned on the primary outcome in run_settings.'
as
select * from plan_budget(0, 0.5, 1.5, 0.5);

create or replace table brief_next_10pct
comment 'Decision brief for adding 10%, primary objective, default caps. Stored for the dashboard.'
as
select * from budget_brief(extra_pct => 0.10);
