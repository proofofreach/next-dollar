-- Live budget optimizer as Unity Catalog SQL table functions, so Genie can answer any budget what-if.
-- Method: conversions = c0 * (spend / spend0) ^ b per campaign, each campaign bounded to
-- [min_scale, max_scale] x current spend, every funded campaign ends at the same marginal return (lam).
-- A log grid over lam (sized from the data) brackets the budget; the plan interpolates linearly between the two
-- bracketing allocations. Both are feasible, so the result is feasible and spends exactly the budget.
-- b is an assumption passed by the caller, not an estimate. Covers reliable campaigns only (>= 30 booked conversions).

create or replace function {{catalog}}.{{schema}}.plan_budget(
  extra_budget DOUBLE DEFAULT 0     COMMENT 'Dollars to add (positive) or remove (negative) on top of current spend of the reliable campaigns. 0 = rebalance the current budget.',
  elasticity   DOUBLE DEFAULT 0.5   COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case; 0.3 is pessimistic, 0.7 optimistic.',
  max_scale    DOUBLE DEFAULT 1.5   COMMENT 'Largest allowed spend as a multiple of current spend. 1.5 = at most +50%.',
  min_scale    DOUBLE DEFAULT 0.5   COMMENT 'Smallest allowed spend as a multiple of current spend. 0.5 = at most -50%. 0 allows pausing.',
  optimize_on  STRING DEFAULT 'booked' COMMENT 'booked = optimize on booked conversions (default). platform = optimize on the ad platform report.',
  extra_pct    DOUBLE DEFAULT NULL  COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%, -0.2 = cut 20%. When set, it replaces extra_budget.'
)
returns table (
  campaign_id STRING, channel STRING, spend_before DOUBLE, spend_after DOUBLE, spend_change DOUBLE,
  booked_before DOUBLE, booked_after DOUBLE, booked_change DOUBLE, marginal_cpa_after DOUBLE
)
comment 'Budget plan per campaign for any budget change, cap and diminishing-returns assumption. Results are scored on booked conversions whatever optimize_on says.'
return
with params as (
  select
    case when elasticity < 0.1 or elasticity > 0.9 then raise_error('elasticity must be between 0.1 and 0.9') else elasticity end as b,
    case when min_scale < 0 or max_scale <= min_scale or max_scale > 10 then raise_error('need 0 <= min_scale < max_scale <= 10') else min_scale end as lo,
    max_scale as hi,
    case when lower(optimize_on) in ('booked', 'credited') then 'booked'
         when lower(optimize_on) in ('platform', 'post_click', 'vendor') then 'platform'
         else raise_error('optimize_on must be booked or platform') end as obj
),
c as (
  select g.campaign_id, g.channel, g.spend as s0, g.booked_conversions as cr0,
         case when p.obj = 'platform' then g.platform_conversions else g.booked_conversions end as c0
  from {{catalog}}.{{schema}}.campaign_economics g cross join params p
  where g.reliable and (p.obj = 'booked' or g.platform_conversions > 0)
),
budget as (
  select sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget) as total,
         case when sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget) > sum(c.s0) * max(p.hi) + 1e-6
                or sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget) < sum(c.s0) * max(p.lo) - 1e-6
              then raise_error(concat('budget is outside what the caps allow: total spend must stay between ',
                                      cast(round(sum(c.s0) * max(p.lo)) as string), ' and ', cast(round(sum(c.s0) * max(p.hi)) as string),
                                      ' (current ', cast(round(sum(c.s0)) as string), ')'))
         end as check_ok
  from c cross join params p
),
-- Marginal return range: lowest at max spend, highest at min spend (floored at 1% of current spend).
lam_range as (
  select min(p.b * c.c0 / c.s0 * pow(p.hi, p.b - 1)) / 2 as lam_min,
         max(p.b * c.c0 / c.s0 * pow(greatest(p.lo, 0.01), p.b - 1)) * 2 as lam_max
  from c cross join params p
),
grid as (
  select exp(ln(r.lam_min) + (ln(r.lam_max) - ln(r.lam_min)) * id / 6000) as lam
  from range(6001) cross join lam_range r
),
alloc as (
  select g.lam, c.campaign_id,
         least(greatest(c.s0 * pow(p.b * c.c0 / (g.lam * c.s0), 1 / (1 - p.b)), p.lo * c.s0), p.hi * c.s0) as s
  from grid g cross join c cross join params p
),
totals as (select lam, sum(s) as t from alloc group by lam),
-- Total spend falls as lam rises. lam_a is the last grid point at or above budget, lam_b the first at or below.
bracket as (
  select max(lam) filter (where t >= b.total) as lam_a,
         min(lam) filter (where t <= b.total) as lam_b
  from totals cross join budget b
  where b.check_ok is null
),
br as (
  select k.lam_a, k.lam_b, ta.t as t_a, tb.t as t_b, b.total
  from bracket k cross join budget b
  join totals ta on ta.lam = k.lam_a
  join totals tb on tb.lam = k.lam_b
),
plan as (
  select a.campaign_id,
         a.s + case when br.t_a = br.t_b then 0 else (br.t_a - br.total) / (br.t_a - br.t_b) end * (bb.s - a.s) as s1
  from alloc a
  join br on a.lam = br.lam_a
  join alloc bb on bb.lam = br.lam_b and bb.campaign_id = a.campaign_id
)
select c.campaign_id, c.channel,
       round(c.s0, 2)                                   as spend_before,
       round(pl.s1, 2)                                  as spend_after,
       round(pl.s1 - c.s0, 2)                           as spend_change,
       round(c.cr0, 1)                                  as booked_before,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b), 1)         as booked_after,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b) - c.cr0, 1) as booked_change,
       round(pl.s1 / nullif(p.b * c.cr0 * pow(pl.s1 / c.s0, p.b), 0), 2) as marginal_cpa_after
from c join plan pl using (campaign_id) cross join params p;


create or replace function {{catalog}}.{{schema}}.budget_summary(
  extra_budget DOUBLE DEFAULT 0      COMMENT 'Dollars to add (positive) or remove (negative) on top of current spend of the reliable campaigns.',
  elasticity   DOUBLE DEFAULT 0.5    COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case.',
  max_scale    DOUBLE DEFAULT 1.5    COMMENT 'Largest allowed spend as a multiple of current spend.',
  min_scale    DOUBLE DEFAULT 0.5    COMMENT 'Smallest allowed spend as a multiple of current spend.',
  optimize_on  STRING DEFAULT 'booked' COMMENT 'booked (default) or platform (the ad platform report).',
  extra_pct    DOUBLE DEFAULT NULL   COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%. When set, it replaces extra_budget.'
)
returns table (
  budget_before DOUBLE, budget_after DOUBLE, booked_before DOUBLE, booked_after DOUBLE,
  gain_from_rebalancing DOUBLE, gain_from_extra_budget DOUBLE, cost_per_extra_conversion DOUBLE,
  avg_cpa_before DOUBLE, avg_cpa_after DOUBLE, dollars_moved DOUBLE, campaigns_raised INT, campaigns_cut INT,
  booked_after_if_optimized_on_booked DOUBLE, conversions_lost_vs_booked_plan DOUBLE
)
comment 'One-row answer to "what happens if we add or cut X?". gain_from_rebalancing = booked conversions from the best rebalance of the current budget (optimized on booked numbers, same caps). gain_from_extra_budget = booked conversions this plan adds on top of that rebalance. cost_per_extra_conversion = extra_budget / gain_from_extra_budget (the marginal CPA of the new money). conversions_lost_vs_booked_plan = how many fewer booked conversions this plan gets than the same budget optimized on booked numbers (0 when optimize_on = booked; answers "what does trusting the platform report cost?" in one call).'
return
-- Baselines are always optimized on booked numbers, so a platform-led plan is judged by what it buys in the books.
with full as (select * from {{catalog}}.{{schema}}.plan_budget(extra_budget, elasticity, max_scale, min_scale, optimize_on, extra_pct)),
reb  as (select * from {{catalog}}.{{schema}}.plan_budget(0, elasticity, max_scale, min_scale, 'booked', NULL)),
best as (select * from {{catalog}}.{{schema}}.plan_budget(extra_budget, elasticity, max_scale, min_scale, 'booked', extra_pct)),
f as (select sum(spend_before) sb, sum(spend_after) sa, sum(booked_before) cb, sum(booked_after) ca,
             sum(greatest(spend_before - spend_after, 0)) moved,
             count_if(spend_change > 1) up, count_if(spend_change < -1) down from full),
r as (select sum(booked_after) ca from reb),
o as (select sum(booked_after) ca from best)
select round(f.sb, 0), round(f.sa, 0), round(f.cb, 0), round(f.ca, 0),
       round(r.ca - f.cb, 0),
       round(f.ca - r.ca, 0),
       round(case when abs(f.sa - f.sb) > 1 then (f.sa - f.sb) / nullif(f.ca - r.ca, 0) end, 2),
       round(f.sb / f.cb, 2), round(f.sa / f.ca, 2),
       round(f.moved, 0), cast(f.up as int), cast(f.down as int),
       round(o.ca, 0), round(o.ca - f.ca, 0)
from f cross join r cross join o;
