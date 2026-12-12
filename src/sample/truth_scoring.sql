-- Truth scoring, synthetic data only.
-- The planner sees only each campaign's totals and one assumed b, so its plans do not depend on the hidden curve.
-- Here the plans are held fixed and the hidden curve is swapped. Every hidden curve passes through the campaign's
-- observed point (current spend s0, current pipeline v0). Each plan is scored by the pipeline it would book under
-- the hidden curve. The oracle knows every hidden curve and solves the same problem (same budget, same caps).
-- share_of_attainable_gain = (plan - today) / (oracle - today), all under the hidden curve.
-- Limit: the stress worlds change the hidden curve only. The daily data is not regenerated, because the planner reads only totals.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table sample_truth_curves
comment 'Synthetic data only: planted hidden response curves per world and reliable campaign. power: v0 * (s / s0)^b. hill: v0 * (1 + kappa) * s / (kappa * s0 + s). Every curve passes through (s0, v0).'
as
with base as (
  select e.campaign_id, e.spend as s0, e.booked_value as v0, g.true_b, g.u7
  from campaign_economics e
  join sample_ground_truth g using (campaign_id)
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

create or replace table truth_plans
comment 'Synthetic data only: the plans that truth scoring scores, per scenario (rebalance, next_10pct), default caps 50-150%. today and pro_rata are baselines; the others come from plan_budget.'
as
-- All plans come from one plan_budget_many call (the engine behind plan_budget). today and pro_rata read spend_before.
with pp as (
  select * from plan_budget_many(transform(array(
      named_struct('plan_id', 1,  'b', 0.5d, 'obj', 'value',    'pct', cast(null as double)),
      named_struct('plan_id', 2,  'b', 0.5d, 'obj', 'platform', 'pct', cast(null as double)),
      named_struct('plan_id', 3,  'b', 0.5d, 'obj', 'platform', 'pct', 0.10d),
      named_struct('plan_id', 4,  'b', 0.5d, 'obj', 'booked',   'pct', cast(null as double)),
      named_struct('plan_id', 5,  'b', 0.5d, 'obj', 'booked',   'pct', 0.10d),
      named_struct('plan_id', 6,  'b', 0.3d, 'obj', 'value',    'pct', cast(null as double)),
      named_struct('plan_id', 7,  'b', 0.3d, 'obj', 'value',    'pct', 0.10d),
      named_struct('plan_id', 8,  'b', 0.5d, 'obj', 'value',    'pct', 0.10d),
      named_struct('plan_id', 9,  'b', 0.7d, 'obj', 'value',    'pct', cast(null as double)),
      named_struct('plan_id', 10, 'b', 0.7d, 'obj', 'value',    'pct', 0.10d)),
    x -> named_struct('plan_id', x.plan_id, 'extra_budget', 0d, 'elasticity', x.b, 'max_scale', 1.5d, 'min_scale', 0.5d,
                      'optimize_on', x.obj, 'extra_pct', x.pct)))
),
spec as (
  select * from values
    (1,  'rebalance',  'today',        cast(null as double), 'before'),
    (1,  'next_10pct', 'today',        null,                 'before'),
    (1,  'next_10pct', 'pro_rata',     null,                 'pro_rata'),
    (2,  'rebalance',  'platform_led', 0.5d,                 'after'),
    (3,  'next_10pct', 'platform_led', 0.5d,                 'after'),
    (4,  'rebalance',  'booked_led',   0.5d,                 'after'),
    (5,  'next_10pct', 'booked_led',   0.5d,                 'after'),
    (6,  'rebalance',  'value_led',    0.3d,                 'after'),
    (7,  'next_10pct', 'value_led',    0.3d,                 'after'),
    (1,  'rebalance',  'value_led',    0.5d,                 'after'),
    (8,  'next_10pct', 'value_led',    0.5d,                 'after'),
    (9,  'rebalance',  'value_led',    0.7d,                 'after'),
    (10, 'next_10pct', 'value_led',    0.7d,                 'after')
    as t(plan_id, scenario, plan, assumed_b, pick)
)
select s.scenario, s.plan, s.assumed_b, p.campaign_id,
       case s.pick when 'before' then p.spend_before when 'pro_rata' then p.spend_before * 1.1 else p.spend_after end as spend_after
from spec s join pp p using (plan_id);

-- Oracle: maximize the sum of hidden-curve value subject to total spend = budget and 0.5 * s0 <= s <= 1.5 * s0.
-- At the optimum every campaign not on a cap has the same marginal value lam. A log grid of 4,001 lam values per world
-- brackets the budget; the plan interpolates linearly between the two bracketing allocations.
-- Grid points are ordered by their integer index (gi): lam rises with gi, so total spend falls with gi.
-- The caps 0.5 and 1.5 are literals here and must equal the caps used for the scored plans.
create or replace table truth_oracle
comment 'Synthetic data only: the best plan under each hidden curve, same budget and caps as the scored plans.'
as
with curves as (select * from sample_truth_curves),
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
  select g.world, g.gi, g.lam, c.campaign_id,
    least(greatest(case c.curve when 'power' then c.s0 * pow(c.b * c.v0 / (g.lam * c.s0), 1 / (1 - c.b))
                                else sqrt(c.v0 * (1 + c.kappa) * c.kappa * c.s0 / g.lam) - c.kappa * c.s0 end, 0.5 * c.s0), 1.5 * c.s0) as s
  from grid g join curves c using (world)
),
totals as (select world, gi, any_value(lam) as lam, sum(s) as t from alloc group by world, gi),
budget as (select world, scenario, sum(s0) * (1 + any_value(extra_pct)) as total from curves cross join scen group by world, scenario),
-- One pass over totals picks both bracket points, their totals and their lam.
br as (
  select b.world, b.scenario, b.total,
         max_by(t.t, t.gi) filter (where t.t >= b.total) as t_a, min_by(t.t, t.gi) filter (where t.t <= b.total) as t_b,
         max_by(t.lam, t.gi) filter (where t.t >= b.total) as lam_a, min_by(t.lam, t.gi) filter (where t.t <= b.total) as lam_b
  from totals t join budget b using (world) group by all
),
-- The two bracketing allocations, recomputed per campaign from their lam (the same expression as in alloc).
pab as (
  select br.world, br.scenario, br.total, br.t_a, br.t_b, c.campaign_id,
    least(greatest(case c.curve when 'power' then c.s0 * pow(c.b * c.v0 / (br.lam_a * c.s0), 1 / (1 - c.b))
                                else sqrt(c.v0 * (1 + c.kappa) * c.kappa * c.s0 / br.lam_a) - c.kappa * c.s0 end, 0.5 * c.s0), 1.5 * c.s0) as s_a,
    least(greatest(case c.curve when 'power' then c.s0 * pow(c.b * c.v0 / (br.lam_b * c.s0), 1 / (1 - c.b))
                                else sqrt(c.v0 * (1 + c.kappa) * c.kappa * c.s0 / br.lam_b) - c.kappa * c.s0 end, 0.5 * c.s0), 1.5 * c.s0) as s_b
  from br join curves c using (world)
)
select world, scenario, campaign_id,
       s_a + case when t_a = t_b then 0 else (t_a - total) / (t_a - t_b) end * (s_b - s_a) as spend_after
from pab;

create or replace table truth_scores
comment 'Synthetic data only. Plans scored under planted hidden curves. share_of_attainable_gain = (plan - today) / (oracle - today).'
as
with c as (select * from sample_truth_curves),
scored as (
  select c.world, p.scenario, p.plan, p.assumed_b,
         sum(case c.curve when 'power' then c.v0 * pow(p.spend_after / c.s0, c.b)
                          else c.v0 * (1 + c.kappa) * p.spend_after / (c.kappa * c.s0 + p.spend_after) end) as outcome
  from c join truth_plans p using (campaign_id)
  group by all
  union all
  select c.world, o.scenario, 'oracle', cast(null as double),
         sum(case c.curve when 'power' then c.v0 * pow(o.spend_after / c.s0, c.b)
                          else c.v0 * (1 + c.kappa) * o.spend_after / (c.kappa * c.s0 + o.spend_after) end)
  from c join truth_oracle o on o.world = c.world and o.campaign_id = c.campaign_id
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

-- Smoke test, demo only: the truth-scoring table the dashboard and the Genie agent read is complete (SM9), and the
-- seeded campaign map and the unmatched queue have the planted size (SM12).
-- 4 worlds x (rebalance: today, 5 plans, oracle = 7; next_10pct: today, pro_rata, 5 plans, oracle = 8) = 60 rows.
select case when t.n <> 60 then raise_error(concat('SM9 truth_scores has ', t.n, ' rows, expected 60'))
            when t.n_null > 0 then raise_error('SM9 truth_scores has NULL shares')
            when m.n_seed <> 16 or q.n <> 4
              then raise_error(concat('SM12 campaign_map has ', m.n_seed, ' demo_seed rows (expected 16); unmatched_campaigns has ', q.n,
                                      ' booked_no_spend rows (expected 4)'))
            else concat('SM9 pass: truth_scores ', t.n, ' rows; SM12 pass: 16 seeded links, 4 CRM campaigns in the queue') end as smoke_truth
from (select count(*) n, count_if(share_of_attainable_gain is null) n_null from truth_scores) t
cross join (select count_if(approved_by = 'demo_seed') n_seed from campaign_map) m
cross join (select count_if(side = 'booked_no_spend') n from unmatched_campaigns) q;
