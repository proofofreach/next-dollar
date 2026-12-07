-- Live budget optimizer as Unity Catalog SQL table functions, so Genie can answer any budget question, not only the precomputed ones.
-- Same method as notebooks/04_reallocation.py: conversions = c0 * (spend / spend0) ^ b, each campaign bounded to
-- [min_scale, max_scale] x current spend, every funded campaign ends at the same marginal return.
-- The notebook solves for that marginal return by bisection; here a log grid brackets it and the plan
-- interpolates linearly between the two bracketing allocations. Both are feasible, so the result is feasible and
-- spends exactly the budget.

create or replace function workspace.next_dollar.plan_budget(
  extra_budget DOUBLE DEFAULT 0     COMMENT 'Indexed dollars to add (positive) or remove (negative) on top of the current $940K. 0 = rebalance the current budget.',
  elasticity   DOUBLE DEFAULT 0.5   COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case; 0.3 is pessimistic, 0.7 optimistic.',
  max_scale    DOUBLE DEFAULT 1.5   COMMENT 'Largest allowed spend as a multiple of current spend. 1.5 = at most +50%.',
  min_scale    DOUBLE DEFAULT 0.5   COMMENT 'Smallest allowed spend as a multiple of current spend. 0.5 = at most -50%. 0 allows pausing.',
  optimize_on  STRING DEFAULT 'credited' COMMENT 'credited = optimize on conversions the advertiser credited (default). post_click = optimize on the vendor report.'
)
returns table (
  campaign STRING, spend_before DOUBLE, spend_after DOUBLE, spend_change DOUBLE,
  credited_before DOUBLE, credited_after DOUBLE, credited_change DOUBLE, marginal_cpa_after DOUBLE
)
comment 'Budget plan per campaign for any total budget, cap and diminishing-returns assumption. Covers the 487 reliable campaigns (94% of spend). Spend is indexed (30-day total of all 675 campaigns = $1M). Results are scored on credited conversions whatever optimize_on says.'
return
with params as (
  select
    case when elasticity < 0.1 or elasticity > 0.9 then raise_error('elasticity must be between 0.1 and 0.9') else elasticity end as b,
    case when min_scale < 0 or max_scale <= min_scale or max_scale > 10 then raise_error('need 0 <= min_scale < max_scale <= 10') else min_scale end as lo,
    max_scale as hi,
    case when lower(optimize_on) not in ('credited', 'post_click') then raise_error('optimize_on must be credited or post_click') else lower(optimize_on) end as obj
),
c as (
  select g.campaign, g.spend_usd as s0, g.credited_conversions as cr0,
         case when p.obj = 'post_click' then g.post_click_conversions else g.credited_conversions end as c0
  from workspace.next_dollar.campaign_economics_gold g cross join params p
  where g.reliable
),
budget as (
  select sum(s0) + extra_budget as total,
         case when sum(s0) + extra_budget > sum(s0) * max(p.hi) + 1e-6 or sum(s0) + extra_budget < sum(s0) * max(p.lo) - 1e-6
              then raise_error('budget is outside what the caps allow: total must stay between min_scale and max_scale times the current $940K')
         end as check_ok
  from c cross join params p
),
grid as (select pow(10, -6 + 9.0 * id / 6000) as lam from range(6001)),  -- marginal return from 1e-6 to 1e3
alloc as (
  select g.lam, c.campaign,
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
  select a.campaign,
         a.s + case when br.t_a = br.t_b then 0 else (br.t_a - br.total) / (br.t_a - br.t_b) end * (bb.s - a.s) as s1
  from alloc a
  join br on a.lam = br.lam_a
  join alloc bb on bb.lam = br.lam_b and bb.campaign = a.campaign
)
select c.campaign,
       round(c.s0, 2)                                   as spend_before,
       round(pl.s1, 2)                                  as spend_after,
       round(pl.s1 - c.s0, 2)                           as spend_change,
       round(c.cr0, 1)                                  as credited_before,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b), 1)         as credited_after,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b) - c.cr0, 1) as credited_change,
       round(pl.s1 / nullif(p.b * c.cr0 * pow(pl.s1 / c.s0, p.b), 0), 2) as marginal_cpa_after
from c join plan pl using (campaign) cross join params p;


create or replace function workspace.next_dollar.budget_summary(
  extra_budget DOUBLE DEFAULT 100000 COMMENT 'Indexed dollars to add (positive) or remove (negative) on top of the current $940K.',
  elasticity   DOUBLE DEFAULT 0.5    COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case.',
  max_scale    DOUBLE DEFAULT 1.5    COMMENT 'Largest allowed spend as a multiple of current spend.',
  min_scale    DOUBLE DEFAULT 0.5    COMMENT 'Smallest allowed spend as a multiple of current spend.',
  optimize_on  STRING DEFAULT 'credited' COMMENT 'credited (default) or post_click (the vendor report).'
)
returns table (
  budget_before DOUBLE, budget_after DOUBLE, credited_before DOUBLE, credited_after DOUBLE,
  gain_from_rebalancing DOUBLE, gain_from_extra_budget DOUBLE, cost_per_extra_conversion DOUBLE,
  avg_cpa_before DOUBLE, avg_cpa_after DOUBLE, dollars_moved DOUBLE, campaigns_raised INT, campaigns_cut INT,
  credited_after_if_optimized_on_credited DOUBLE, conversions_lost_vs_credited_plan DOUBLE
)
comment 'One-row answer to "what happens if we add or cut X?". gain_from_rebalancing = credited conversions from the best rebalance of the current budget (optimized on credited numbers, same caps); gain_from_extra_budget = credited conversions this plan adds on top of that rebalance. With optimize_on = post_click this shows what a vendor-led plan really buys; cost_per_extra_conversion = extra_budget / gain_from_extra_budget (the marginal CPA of the new money). conversions_lost_vs_credited_plan = how many fewer credited conversions this plan gets than the same budget optimized on credited numbers (0 when optimize_on = credited; answers "what does trusting the vendor report cost?" in one call). Spend is indexed.'
return
with full as (select * from workspace.next_dollar.plan_budget(extra_budget, elasticity, max_scale, min_scale, optimize_on)),
-- Baseline is always the best rebalance on credited numbers, so a post_click plan is judged by what it buys in the advertiser's books.
reb  as (select * from workspace.next_dollar.plan_budget(0, elasticity, max_scale, min_scale, 'credited')),
best as (select * from workspace.next_dollar.plan_budget(extra_budget, elasticity, max_scale, min_scale, 'credited')),
f as (select sum(spend_before) sb, sum(spend_after) sa, sum(credited_before) cb, sum(credited_after) ca,
             sum(greatest(spend_before - spend_after, 0)) moved,
             count_if(spend_change > 1) up, count_if(spend_change < -1) down from full),
r as (select sum(credited_after) ca from reb),
o as (select sum(credited_after) ca from best)
select round(f.sb, 0), round(f.sa, 0), round(f.cb, 0), round(f.ca, 0),
       round(r.ca - f.cb, 0),
       round(f.ca - r.ca, 0),
       round(case when abs(f.sa - f.sb) > 1 then (f.sa - f.sb) / nullif(f.ca - r.ca, 0) end, 2),
       round(f.sb / f.cb, 2), round(f.sa / f.ca, 2),
       round(f.moved, 0), cast(f.up as int), cast(f.down as int),
       round(o.ca, 0), round(o.ca - f.ca, 0)
from f cross join r cross join o;
