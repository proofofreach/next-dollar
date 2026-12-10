-- Budget planning functions as Unity Catalog SQL table functions, so Genie can answer any budget what-if.
-- Method: outcome = outcome0 * (spend / spend0) ^ b per campaign, the same b for every campaign, each campaign bounded to
-- [min_scale, max_scale] x current spend; every campaign inside its caps ends at the same marginal return (lam).
-- With one b for all campaigns, marginal cost = average cost / b, so this ranks campaigns by average outcome per unit of spend
-- and the caps decide how far money moves. It is a cap-bounded ranking, not a measured response model.
-- A log grid over lam (sized from the data) brackets the budget; the plan interpolates linearly between the two
-- bracketing allocations. Both are feasible, so the result is feasible and spends exactly the budget.
-- b is an assumption passed by the caller, not an estimate. Covers reliable campaigns (>= 30 booked conversions)
-- over the mature window in run_settings.

-- plan_budget_many is the one implementation. It plans many budgets in one query: plans that share b, caps and
-- objective share one lam grid, and only the bracketing step runs per plan. plan_budget, budget_summary,
-- budget_brief and the stored scenarios all call it, so every caller gets the same numbers.
-- optimize_on and score_on: the strings 'null', '', 'none' and 'default' mean the same as NULL (the primary outcome),
-- because a language model sometimes passes NULL as a string.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace function plan_budget_many(
  plans ARRAY<STRUCT<plan_id: INT, extra_budget: DOUBLE, elasticity: DOUBLE, max_scale: DOUBLE, min_scale: DOUBLE, optimize_on: STRING, extra_pct: DOUBLE>>
    COMMENT 'One struct per plan, with the arguments of plan_budget. plan_id labels the output rows.'
)
returns table (
  plan_id INT,
  campaign_id STRING, channel STRING, spend_before DOUBLE, spend_after DOUBLE, spend_change DOUBLE,
  booked_before DOUBLE, booked_after DOUBLE, booked_change DOUBLE, marginal_cpa_after DOUBLE,
  value_before DOUBLE, value_after DOUBLE, value_change DOUBLE, cap_status STRING COMMENT 'One of at_max, at_min, inside'
)
comment 'plan_budget for many argument sets in one query. Plans with the same b, caps and objective share one grid. Used by plan_budget, budget_summary, budget_brief and the stored scenarios.'
return
with st as (select primary_outcome from run_settings),
req as (select q.* from (select explode(plans) as q)),
params as (
  select r.plan_id, r.extra_budget, r.extra_pct,
    case when coalesce(r.elasticity, 0.5) < 0.1 or coalesce(r.elasticity, 0.5) > 0.9 then raise_error('elasticity must be between 0.1 and 0.9')
         else coalesce(r.elasticity, 0.5) end as b,
    case when coalesce(r.min_scale, 0.5) < 0 or coalesce(r.max_scale, 1.5) <= coalesce(r.min_scale, 0.5) or coalesce(r.max_scale, 1.5) > 10
         then raise_error('need 0 <= min_scale < max_scale <= 10') else coalesce(r.min_scale, 0.5) end as lo,
    coalesce(r.max_scale, 1.5) as hi,
    case when lower(trim(coalesce(r.optimize_on, 'primary'))) in ('primary', 'null', '', 'none', 'default') then st.primary_outcome
         when lower(r.optimize_on) in ('booked', 'credited') then 'booked'
         when lower(r.optimize_on) in ('value', 'pipeline') then 'value'
         when lower(r.optimize_on) in ('platform', 'vendor', 'post_click', 'leads') then 'platform'
         else raise_error('optimize_on must be booked, value or platform') end as obj
  from req r cross join st
),
-- One grid per distinct (b, lo, hi, obj).
gk as (
  select k.*,
         case when k.obj = 'value' and coalesce((select sum(booked_value) from campaign_economics where reliable), 0) <= 0
              then raise_error("no booked value in the input; use optimize_on => 'booked'") end as value_ok
  from (select distinct b, lo, hi, obj from params) k
),
c as (
  select k.b, k.lo, k.hi, k.obj,
         g.campaign_id, g.channel, g.spend as s0, g.booked_conversions as cr0, coalesce(g.booked_value, 0) as v0,
         case k.obj when 'platform' then g.platform_conversions when 'value' then g.booked_value else g.booked_conversions end as c0
  from campaign_economics g cross join gk k
  where g.reliable and k.value_ok is null
),
cur as (select sum(spend) as s0 from campaign_economics where reliable),
budget as (
  select p.plan_id, p.b, p.lo, p.hi, p.obj,
         cur.s0 + coalesce(p.extra_pct * cur.s0, p.extra_budget, 0) as total,
         case when cur.s0 + coalesce(p.extra_pct * cur.s0, p.extra_budget, 0) > cur.s0 * p.hi + 1e-6
                or cur.s0 + coalesce(p.extra_pct * cur.s0, p.extra_budget, 0) < cur.s0 * p.lo - 1e-6
              then raise_error(concat('budget is outside what the caps allow: total spend must stay between $',
                                      format_number(cur.s0 * p.lo, 0), ' and $', format_number(cur.s0 * p.hi, 0),
                                      ' (current $', format_number(cur.s0, 0), ')'))
         end as check_ok
  from params p cross join cur
),
-- Marginal return range over campaigns with a positive objective count:
-- lowest at max spend, highest at min spend (floored at 1% of current spend).
lam_range as (
  select b, lo, hi, obj,
         min(b * c0 / s0 * pow(hi, b - 1)) / 2 as lam_min,
         max(b * c0 / s0 * pow(greatest(lo, 0.01), b - 1)) * 2 as lam_max
  from c
  where c0 > 0
  group by b, lo, hi, obj
),
grid as (
  select r.b, r.lo, r.hi, r.obj, g.id as gi, exp(ln(r.lam_min) + (ln(r.lam_max) - ln(r.lam_min)) * g.id / 6000) as lam
  from lam_range r cross join range(6001) g
),
-- A campaign whose objective count is 0 goes to min_scale.
totals as (
  select g.b, g.lo, g.hi, g.obj, g.gi, any_value(g.lam) as lam,
         sum(least(greatest(c.s0 * pow(greatest(c.b * c.c0, 0) / (g.lam * c.s0), 1 / (1 - c.b)), c.lo * c.s0), c.hi * c.s0)) as t
  from grid g join c using (b, lo, hi, obj)
  group by g.b, g.lo, g.hi, g.obj, g.gi
),
-- lam rises with the grid index gi and total spend falls. gi_a is the last grid point at or above budget,
-- gi_b the first at or below. One pass over totals also picks their totals and lam.
br as (
  select bu.plan_id, bu.b, bu.lo, bu.hi, bu.obj, any_value(bu.total) as total,
         max(t.gi) filter (where t.t >= bu.total) as gi_a,
         min(t.gi) filter (where t.t <= bu.total) as gi_b,
         max_by(t.t, t.gi) filter (where t.t >= bu.total) as t_a,
         min_by(t.t, t.gi) filter (where t.t <= bu.total) as t_b,
         max_by(t.lam, t.gi) filter (where t.t >= bu.total) as lam_a,
         min_by(t.lam, t.gi) filter (where t.t <= bu.total) as lam_b
  from budget bu join totals t using (b, lo, hi, obj)
  where bu.check_ok is null
  group by bu.plan_id, bu.b, bu.lo, bu.hi, bu.obj
),
-- The two bracketing allocations, recomputed per campaign from their lam (the same expression as in totals).
plan as (
  select br.plan_id, c.*,
         least(greatest(c.s0 * pow(greatest(c.b * c.c0, 0) / (br.lam_a * c.s0), 1 / (1 - c.b)), c.lo * c.s0), c.hi * c.s0) as s_a,
         least(greatest(c.s0 * pow(greatest(c.b * c.c0, 0) / (br.lam_b * c.s0), 1 / (1 - c.b)), c.lo * c.s0), c.hi * c.s0) as s_b,
         br.t_a, br.t_b, br.total
  from br join c using (b, lo, hi, obj)
),
pl as (
  select plan.*, s_a + case when t_a = t_b then 0 else (t_a - total) / (t_a - t_b) end * (s_b - s_a) as s1
  from plan
)
select pl.plan_id, pl.campaign_id, pl.channel,
       round(pl.s0, 2)                                     as spend_before,
       round(pl.s1, 2)                                     as spend_after,
       round(pl.s1 - pl.s0, 2)                             as spend_change,
       round(pl.cr0, 1)                                    as booked_before,
       round(pl.cr0 * pow(pl.s1 / pl.s0, pl.b), 1)         as booked_after,
       round(pl.cr0 * pow(pl.s1 / pl.s0, pl.b) - pl.cr0, 1) as booked_change,
       round(pl.s1 / nullif(pl.b * pl.cr0 * pow(pl.s1 / pl.s0, pl.b), 0), 2) as marginal_cpa_after,
       round(pl.v0, 0)                                     as value_before,
       round(pl.v0 * pow(pl.s1 / pl.s0, pl.b), 0)          as value_after,
       round(pl.v0 * pow(pl.s1 / pl.s0, pl.b) - pl.v0, 0)  as value_change,
       case when pl.s1 >= pl.hi * pl.s0 * (1 - 1e-6) then 'at_max'
            when pl.s1 <= pl.lo * pl.s0 * (1 + 1e-6) then 'at_min'
            else 'inside' end                              as cap_status
from pl;

create or replace function plan_budget(
  extra_budget DOUBLE DEFAULT 0     COMMENT 'Spend to add (positive) or remove (negative), in run_settings.currency, on top of current spend of the reliable campaigns. 0 = rebalance the current budget.',
  elasticity   DOUBLE DEFAULT 0.5   COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case; 0.3 is pessimistic, 0.7 optimistic. NULL = 0.5.',
  max_scale    DOUBLE DEFAULT 1.5   COMMENT 'Largest allowed spend as a multiple of current spend. 1.5 = at most +50%. NULL = 1.5.',
  min_scale    DOUBLE DEFAULT 0.5   COMMENT 'Smallest allowed spend as a multiple of current spend. 0.5 = at most -50%. 0 allows pausing. NULL = 0.5.',
  optimize_on  STRING DEFAULT NULL  COMMENT 'What the plan maximizes. Leave it out to use run_settings.primary_outcome. booked = booked conversions. value (or pipeline) = booked value. platform (or vendor, leads) = the ad platform count.',
  extra_pct    DOUBLE DEFAULT NULL  COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%, -0.2 = cut 20%. When set, it replaces extra_budget.'
)
returns table (
  campaign_id STRING, channel STRING, spend_before DOUBLE, spend_after DOUBLE, spend_change DOUBLE,
  booked_before DOUBLE, booked_after DOUBLE, booked_change DOUBLE, marginal_cpa_after DOUBLE,
  value_before DOUBLE, value_after DOUBLE, value_change DOUBLE, cap_status STRING COMMENT 'One of at_max, at_min, inside'
)
comment 'Budget plan per campaign under one assumed curve for every campaign. With one b for all campaigns this ranks campaigns by average outcome per unit of spend; the caps decide how far money moves.'
return
select campaign_id, channel, spend_before, spend_after, spend_change, booked_before, booked_after, booked_change,
       marginal_cpa_after, value_before, value_after, value_change, cap_status
from plan_budget_many(array(named_struct(
  'plan_id', 0, 'extra_budget', extra_budget, 'elasticity', elasticity, 'max_scale', max_scale,
  'min_scale', min_scale, 'optimize_on', optimize_on, 'extra_pct', extra_pct)));


create or replace function budget_summary_many(
  scenarios ARRAY<STRUCT<scenario_id: INT, extra_budget: DOUBLE, elasticity: DOUBLE, max_scale: DOUBLE, min_scale: DOUBLE, optimize_on: STRING, extra_pct: DOUBLE, score_on: STRING>>
    COMMENT 'One struct per scenario, with the arguments of budget_summary. scenario_id labels the output rows.'
)
returns table (
  scenario_id INT,
  optimize_on STRING, score_on STRING,
  budget_before DOUBLE, budget_after DOUBLE, booked_before DOUBLE, booked_after DOUBLE, value_before DOUBLE, value_after DOUBLE,
  gain_total DOUBLE, gain_from_rebalancing DOUBLE, gain_from_extra_budget DOUBLE,
  cost_per_extra_conversion DOUBLE, value_per_extra_dollar DOUBLE,
  avg_cpa_before DOUBLE, avg_cpa_after DOUBLE, avg_value_per_dollar_before DOUBLE, avg_value_per_dollar_after DOUBLE,
  dollars_moved DOUBLE, campaigns_raised INT, campaigns_cut INT, campaigns_at_max INT, campaigns_at_min INT,
  reference_after DOUBLE, loss_vs_reference_plan DOUBLE, loss_at_current_budget DOUBLE, loss_from_extra_budget DOUBLE,
  loss_pct_of_reference DOUBLE, share_of_gain_kept DOUBLE
)
comment 'budget_summary for many argument sets in one query: all plans go through one plan_budget_many call. Used by budget_summary and the stored scenarios.'
return
with st as (select primary_outcome from run_settings),
sc as (
  select q.scenario_id,
         case when lower(trim(coalesce(q.score_on, 'primary'))) in ('primary', 'null', '', 'none', 'default') then st.primary_outcome
              when lower(q.score_on) in ('booked', 'credited') then 'booked'
              when lower(q.score_on) in ('value', 'pipeline') then 'value'
              else raise_error('score_on must be booked or value') end as unit,
         case when lower(trim(coalesce(q.optimize_on, 'primary'))) in ('primary', 'null', '', 'none', 'default') then st.primary_outcome
              when lower(q.optimize_on) in ('booked', 'credited') then 'booked'
              when lower(q.optimize_on) in ('value', 'pipeline') then 'value'
              when lower(q.optimize_on) in ('platform', 'vendor', 'post_click', 'leads') then 'platform'
              else raise_error('optimize_on must be booked, value or platform') end as obj
  from (select explode(scenarios) as q) cross join st
),
-- Four plans per scenario (plan_id = 4 * scenario_id + role): 0 = this plan, 1 = this rule at the current budget,
-- 2 = reference plan (planned on the score unit), 3 = reference plan at the current budget.
pp as (
  select cast(plan_id div 4 as int) as scenario_id, plan_id % 4 as role, *
  from plan_budget_many(flatten(transform(scenarios, x -> array(
    named_struct('plan_id', 4 * x.scenario_id,     'extra_budget', x.extra_budget, 'elasticity', x.elasticity, 'max_scale', x.max_scale,
                 'min_scale', x.min_scale, 'optimize_on', x.optimize_on, 'extra_pct', x.extra_pct),
    named_struct('plan_id', 4 * x.scenario_id + 1, 'extra_budget', cast(0 as double), 'elasticity', x.elasticity, 'max_scale', x.max_scale,
                 'min_scale', x.min_scale, 'optimize_on', x.optimize_on, 'extra_pct', cast(null as double)),
    named_struct('plan_id', 4 * x.scenario_id + 2, 'extra_budget', x.extra_budget, 'elasticity', x.elasticity, 'max_scale', x.max_scale,
                 'min_scale', x.min_scale, 'optimize_on', coalesce(x.score_on, 'primary'), 'extra_pct', x.extra_pct),
    named_struct('plan_id', 4 * x.scenario_id + 3, 'extra_budget', cast(0 as double), 'elasticity', x.elasticity, 'max_scale', x.max_scale,
                 'min_scale', x.min_scale, 'optimize_on', coalesce(x.score_on, 'primary'), 'extra_pct', cast(null as double))))))
),
agg as (
  -- Plan columns are rounded to 0-2 decimals. They are summed as decimals, so the totals are exact and do not depend
  -- on summation order (a double sum can land just below a .5 and round the other way).
  select scenario_id,
         cast(sum(cast(spend_before as decimal(38, 2))) filter (where role = 0) as double) sb,
         cast(sum(cast(spend_after as decimal(38, 2))) filter (where role = 0) as double) sa,
         cast(sum(cast(booked_before as decimal(38, 1))) filter (where role = 0) as double) b0,
         cast(sum(cast(booked_after as decimal(38, 1))) filter (where role = 0) as double) b1,
         cast(sum(cast(value_before as decimal(38, 0))) filter (where role = 0) as double) v0,
         cast(sum(cast(value_after as decimal(38, 0))) filter (where role = 0) as double) v1,
         cast(sum(cast(greatest(spend_before - spend_after, 0) as decimal(38, 2))) filter (where role = 0) as double) moved,
         count_if(role = 0 and spend_change > 1) up, count_if(role = 0 and spend_change < -1) down,
         count_if(role = 0 and cap_status = 'at_max') at_max, count_if(role = 0 and cap_status = 'at_min') at_min,
         cast(sum(cast(booked_after as decimal(38, 1))) filter (where role = 1) as double) tr_b1,
         cast(sum(cast(value_after as decimal(38, 0))) filter (where role = 1) as double) tr_v1,
         cast(sum(cast(booked_after as decimal(38, 1))) filter (where role = 2) as double) r_b1,
         cast(sum(cast(value_after as decimal(38, 0))) filter (where role = 2) as double) r_v1,
         cast(sum(cast(booked_after as decimal(38, 1))) filter (where role = 3) as double) rr_b1,
         cast(sum(cast(value_after as decimal(38, 0))) filter (where role = 3) as double) rr_v1
  from pp group by scenario_id
),
s as (
  select sc.scenario_id, sc.obj, sc.unit, t.sb, t.sa, t.b0, t.b1, t.v0, t.v1, t.moved, t.up, t.down, t.at_max, t.at_min,
         case sc.unit when 'value' then t.v0 else t.b0 end as score_today,
         case sc.unit when 'value' then t.v1 else t.b1 end as score_this,
         case sc.unit when 'value' then t.tr_v1 else t.tr_b1 end as score_this_reb,
         case sc.unit when 'value' then t.r_v1 else t.r_b1 end as score_ref,
         case sc.unit when 'value' then t.rr_v1 else t.rr_b1 end as score_ref_reb,
         t.tr_b1 as booked_this_reb, t.tr_v1 as value_this_reb
  from agg t join sc using (scenario_id)
)
select scenario_id, obj, unit,
       round(sb, 0), round(sa, 0), round(b0, 0), round(b1, 0), round(v0, 0), round(v1, 0),
       round(score_this - score_today, 0),
       round(score_this_reb - score_today, 0),
       round(score_this - score_this_reb, 0),
       round(case when abs(sa - sb) > 1 then (sa - sb) / nullif(b1 - booked_this_reb, 0) end, 2),
       round(case when abs(sa - sb) > 1 and v0 > 0 then (v1 - value_this_reb) / (sa - sb) end, 2),
       round(sb / nullif(b0, 0), 2), round(sa / nullif(b1, 0), 2),
       round(v0 / nullif(sb, 0), 4), round(v1 / nullif(sa, 0), 4),
       round(moved, 0), cast(up as int), cast(down as int), cast(at_max as int), cast(at_min as int),
       round(score_ref, 0),
       round(score_ref - score_this, 0),
       round(score_ref_reb - score_this_reb, 0),
       round((score_ref - score_this) - (score_ref_reb - score_this_reb), 0),
       round((score_ref - score_this) / nullif(score_ref, 0), 4),
       round(case when score_ref - score_today >= 1 then (score_this - score_today) / (score_ref - score_today) end, 4)
from s;


create or replace function budget_summary(
  extra_budget DOUBLE DEFAULT 0      COMMENT 'Spend to add (positive) or remove (negative), in run_settings.currency, on top of current spend of the reliable campaigns.',
  elasticity   DOUBLE DEFAULT 0.5    COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case. NULL = 0.5.',
  max_scale    DOUBLE DEFAULT 1.5    COMMENT 'Largest allowed spend as a multiple of current spend. NULL = 1.5.',
  min_scale    DOUBLE DEFAULT 0.5    COMMENT 'Smallest allowed spend as a multiple of current spend. NULL = 0.5.',
  optimize_on  STRING DEFAULT NULL   COMMENT 'What this plan maximizes: booked, value or platform. Leave it out to use run_settings.primary_outcome.',
  extra_pct    DOUBLE DEFAULT NULL   COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%. When set, it replaces extra_budget.',
  score_on     STRING DEFAULT NULL   COMMENT 'Unit the plan is judged in: booked or value. Leave it out to use run_settings.primary_outcome. platform is not allowed.'
)
returns table (
  optimize_on STRING, score_on STRING,
  budget_before DOUBLE, budget_after DOUBLE, booked_before DOUBLE, booked_after DOUBLE, value_before DOUBLE, value_after DOUBLE,
  gain_total DOUBLE, gain_from_rebalancing DOUBLE, gain_from_extra_budget DOUBLE,
  cost_per_extra_conversion DOUBLE, value_per_extra_dollar DOUBLE,
  avg_cpa_before DOUBLE, avg_cpa_after DOUBLE, avg_value_per_dollar_before DOUBLE, avg_value_per_dollar_after DOUBLE,
  dollars_moved DOUBLE, campaigns_raised INT, campaigns_cut INT, campaigns_at_max INT, campaigns_at_min INT,
  reference_after DOUBLE, loss_vs_reference_plan DOUBLE, loss_at_current_budget DOUBLE, loss_from_extra_budget DOUBLE,
  loss_pct_of_reference DOUBLE, share_of_gain_kept DOUBLE
)
comment "One-row answer to 'what happens if we add or cut X?'. gain_from_rebalancing and gain_from_extra_budget both use this plan's own rule, so they add up to gain_total. To judge a platform-led plan, read loss_vs_reference_plan (total shortfall against the same budget planned on the score unit), loss_pct_of_reference and share_of_gain_kept. loss_at_current_budget shows how much of the shortfall exists before any new money. Never divide a loss by gain_from_extra_budget."
return
select * except (scenario_id)
from budget_summary_many(array(named_struct(
  'scenario_id', 0, 'extra_budget', extra_budget, 'elasticity', elasticity, 'max_scale', max_scale, 'min_scale', min_scale,
  'optimize_on', optimize_on, 'extra_pct', extra_pct, 'score_on', score_on)));
