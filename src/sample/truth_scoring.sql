-- Truth scoring, synthetic data only.
-- The planner sees only each campaign's totals and one assumed b, so its plans do not depend on the hidden curve.
-- Here the plans are held fixed and the hidden curve is swapped. Every hidden curve passes through the campaign's
-- observed point (current spend s0, current pipeline v0). Each plan is scored by the pipeline it would book under
-- the hidden curve. The oracle knows every hidden curve and solves the same problem (same budget, same caps).
-- share_of_attainable_gain = (plan - today) / (oracle - today), all under the hidden curve.
-- Limit: the stress worlds change the hidden curve only. The daily data is not regenerated, because the planner reads only totals.

create or replace table {{catalog}}.{{schema}}.sample_truth_curves
comment 'Synthetic data only: planted hidden response curves per world and reliable campaign. power: v0 * (s / s0)^b. hill: v0 * (1 + kappa) * s / (kappa * s0 + s). Every curve passes through (s0, v0).'
as
with base as (
  select e.campaign_id, e.spend as s0, e.booked_value as v0, g.true_b, g.u7
  from {{catalog}}.{{schema}}.campaign_economics e
  join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
  where e.reliable
),
ranked as (select *, percent_rank() over (order by v0 / s0 desc) as eff_rank from base)
select 'power_b05' as world, campaign_id, s0, v0, 'power' as curve, cast(0.5 as double) as b, cast(null as double) as kappa from ranked
union all
select 'power_mixed_b', campaign_id, s0, v0, 'power', cast(true_b as double), cast(null as double) from ranked
union all
select 'hill_random', campaign_id, s0, v0, 'hill', cast(null as double), (0.2 + 0.6 * u7) / (1 - (0.2 + 0.6 * u7)) from ranked
union all
select 'hill_saturated_winners', campaign_id, s0, v0, 'hill', cast(null as double), (0.1 + 0.75 * eff_rank) / (1 - (0.1 + 0.75 * eff_rank)) from ranked;

create or replace table {{catalog}}.{{schema}}.truth_plans
comment 'Synthetic data only: the plans that truth scoring scores, per scenario (rebalance, next_10pct), default caps 50-150%. today and pro_rata are baselines; the others come from plan_budget.'
as
select 'rebalance' as scenario, 'today' as plan, cast(null as double) as assumed_b, campaign_id, spend_before as spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'value')
union all select 'next_10pct', 'today', null, campaign_id, spend_before from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'value')
union all select 'next_10pct', 'pro_rata', null, campaign_id, spend_before * 1.1 from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'value')
union all select 'rebalance', 'platform_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'platform')
union all select 'next_10pct', 'platform_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'platform', 0.10)
union all select 'rebalance', 'booked_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'booked')
union all select 'next_10pct', 'booked_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'booked', 0.10)
union all select 'rebalance', 'value_led', 0.3, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.3, 1.5, 0.5, 'value')
union all select 'next_10pct', 'value_led', 0.3, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.3, 1.5, 0.5, 'value', 0.10)
union all select 'rebalance', 'value_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'value')
union all select 'next_10pct', 'value_led', 0.5, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.5, 1.5, 0.5, 'value', 0.10)
union all select 'rebalance', 'value_led', 0.7, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.7, 1.5, 0.5, 'value')
union all select 'next_10pct', 'value_led', 0.7, campaign_id, spend_after from {{catalog}}.{{schema}}.plan_budget(0, 0.7, 1.5, 0.5, 'value', 0.10);

-- Oracle: maximize the sum of hidden-curve value subject to total spend = budget and 0.5 * s0 <= s <= 1.5 * s0.
-- At the optimum every campaign not on a cap has the same marginal value lam. A log grid of 4,001 lam values per world
-- brackets the budget; the plan interpolates linearly between the two bracketing allocations.
-- Grid points are joined by their integer index (gi): lam rises with gi, so total spend falls with gi.
-- The caps 0.5 and 1.5 are literals here and must equal the caps used for the scored plans.
create or replace table {{catalog}}.{{schema}}.truth_oracle
comment 'Synthetic data only: the best plan under each hidden curve, same budget and caps as the scored plans.'
as
with curves as (select * from {{catalog}}.{{schema}}.sample_truth_curves),
scen as (select 'rebalance' as scenario, 0.0 as extra_pct union all select 'next_10pct', 0.1),
m as (
  select *,
    case curve when 'power' then b * v0 / s0 * pow(1.5, b - 1) else v0 * (1 + kappa) * kappa * s0 / pow(kappa * s0 + 1.5 * s0, 2) end as m_at_max,
    case curve when 'power' then b * v0 / s0 * pow(0.5, b - 1) else v0 * (1 + kappa) * kappa * s0 / pow(kappa * s0 + 0.5 * s0, 2) end as m_at_min
  from curves
),
rng as (select world, min(m_at_max) / 2 as lam_min, max(m_at_min) * 2 as lam_max from m group by world),
grid as (select r.world, g.id as gi, exp(ln(r.lam_min) + (ln(r.lam_max) - ln(r.lam_min)) * g.id / 4000) as lam from rng r cross join range(4001) g),
alloc as (
  select g.world, g.gi, c.campaign_id,
    least(greatest(case c.curve when 'power' then c.s0 * pow(c.b * c.v0 / (g.lam * c.s0), 1 / (1 - c.b))
                                else sqrt(c.v0 * (1 + c.kappa) * c.kappa * c.s0 / g.lam) - c.kappa * c.s0 end, 0.5 * c.s0), 1.5 * c.s0) as s
  from grid g join curves c using (world)
),
totals as (select world, gi, sum(s) as t from alloc group by world, gi),
budget as (select world, scenario, sum(s0) * (1 + any_value(extra_pct)) as total from curves cross join scen group by world, scenario),
bracket as (
  select b.world, b.scenario, b.total, max(t.gi) filter (where t.t >= b.total) as gi_a, min(t.gi) filter (where t.t <= b.total) as gi_b
  from totals t join budget b using (world) group by all
),
br as (
  select k.*, ta.t as t_a, tb.t as t_b
  from bracket k join totals ta on ta.world = k.world and ta.gi = k.gi_a join totals tb on tb.world = k.world and tb.gi = k.gi_b
),
-- Each side is filtered to its bracket point before the two allocations are joined.
pa as (select br.world, br.scenario, br.total, br.t_a, br.t_b, a.campaign_id, a.s from br join alloc a on a.world = br.world and a.gi = br.gi_a),
pb as (select br.world, br.scenario, b.campaign_id, b.s from br join alloc b on b.world = br.world and b.gi = br.gi_b)
select pa.world, pa.scenario, pa.campaign_id,
       pa.s + case when pa.t_a = pa.t_b then 0 else (pa.t_a - pa.total) / (pa.t_a - pa.t_b) end * (pb.s - pa.s) as spend_after
from pa join pb using (world, scenario, campaign_id);

create or replace table {{catalog}}.{{schema}}.truth_scores
comment 'Synthetic data only. Plans scored under planted hidden curves. share_of_attainable_gain = (plan - today) / (oracle - today).'
as
with c as (select * from {{catalog}}.{{schema}}.sample_truth_curves),
scored as (
  select c.world, p.scenario, p.plan, p.assumed_b,
         sum(case c.curve when 'power' then c.v0 * pow(p.spend_after / c.s0, c.b)
                          else c.v0 * (1 + c.kappa) * p.spend_after / (c.kappa * c.s0 + p.spend_after) end) as outcome
  from c join {{catalog}}.{{schema}}.truth_plans p using (campaign_id)
  group by all
  union all
  select c.world, o.scenario, 'oracle', cast(null as double),
         sum(case c.curve when 'power' then c.v0 * pow(o.spend_after / c.s0, c.b)
                          else c.v0 * (1 + c.kappa) * o.spend_after / (c.kappa * c.s0 + o.spend_after) end)
  from c join {{catalog}}.{{schema}}.truth_oracle o on o.world = c.world and o.campaign_id = c.campaign_id
  group by all
),
ref as (
  select world, scenario,
         max(outcome) filter (where plan = 'today') as outcome_today,
         max(outcome) filter (where plan = 'oracle') as outcome_oracle
  from scored group by all
)
select s.world, s.scenario, s.plan, s.assumed_b,
       round(r.outcome_today, 0) as outcome_today, round(s.outcome, 0) as outcome_plan, round(r.outcome_oracle, 0) as outcome_oracle,
       round(s.outcome / r.outcome_today - 1, 4) as pct_vs_today,
       round((s.outcome - r.outcome_today) / (r.outcome_oracle - r.outcome_today), 4) as share_of_attainable_gain
from scored s join ref r using (world, scenario);
