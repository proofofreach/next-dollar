-- Budget planning functions as Unity Catalog SQL table functions, so Genie can answer any budget what-if.
-- Method: outcome = outcome0 * (spend / spend0) ^ b per campaign, the same b for every campaign, each campaign bounded to
-- [min_scale, max_scale] x current spend; every campaign inside its caps ends at the same marginal return (lam).
-- With one b for all campaigns, marginal cost = average cost / b, so this ranks campaigns by average outcome per dollar
-- and the caps decide how far money moves. It is a cap-bounded ranking, not a measured response model.
-- A log grid over lam (sized from the data) brackets the budget; the plan interpolates linearly between the two
-- bracketing allocations. Both are feasible, so the result is feasible and spends exactly the budget.
-- b is an assumption passed by the caller, not an estimate. Covers reliable campaigns (>= 30 booked conversions)
-- over the mature window in run_settings.

create or replace function {{catalog}}.{{schema}}.plan_budget(
  extra_budget DOUBLE DEFAULT 0     COMMENT 'Dollars to add (positive) or remove (negative) on top of current spend of the reliable campaigns. 0 = rebalance the current budget.',
  elasticity   DOUBLE DEFAULT 0.5   COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case; 0.3 is pessimistic, 0.7 optimistic. NULL = 0.5.',
  max_scale    DOUBLE DEFAULT 1.5   COMMENT 'Largest allowed spend as a multiple of current spend. 1.5 = at most +50%. NULL = 1.5.',
  min_scale    DOUBLE DEFAULT 0.5   COMMENT 'Smallest allowed spend as a multiple of current spend. 0.5 = at most -50%. 0 allows pausing. NULL = 0.5.',
  optimize_on  STRING DEFAULT NULL  COMMENT 'What the plan maximizes. NULL or primary = run_settings.primary_outcome. booked = booked conversions. value (or pipeline) = booked value. platform (or vendor, leads) = the ad platform count.',
  extra_pct    DOUBLE DEFAULT NULL  COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%, -0.2 = cut 20%. When set, it replaces extra_budget.'
)
returns table (
  campaign_id STRING, channel STRING, spend_before DOUBLE, spend_after DOUBLE, spend_change DOUBLE,
  booked_before DOUBLE, booked_after DOUBLE, booked_change DOUBLE, marginal_cpa_after DOUBLE,
  value_before DOUBLE, value_after DOUBLE, value_change DOUBLE, cap_status STRING
)
comment 'Budget plan per campaign under one assumed curve for every campaign. With one b for all campaigns this ranks campaigns by average outcome per dollar; the caps decide how far money moves.'
return
with st as (select primary_outcome from {{catalog}}.{{schema}}.run_settings),
params as (
  select
    case when coalesce(elasticity, 0.5) < 0.1 or coalesce(elasticity, 0.5) > 0.9 then raise_error('elasticity must be between 0.1 and 0.9')
         else coalesce(elasticity, 0.5) end as b,
    case when coalesce(min_scale, 0.5) < 0 or coalesce(max_scale, 1.5) <= coalesce(min_scale, 0.5) or coalesce(max_scale, 1.5) > 10
         then raise_error('need 0 <= min_scale < max_scale <= 10') else coalesce(min_scale, 0.5) end as lo,
    coalesce(max_scale, 1.5) as hi,
    case when lower(coalesce(optimize_on, 'primary')) = 'primary' then st.primary_outcome
         when lower(optimize_on) in ('booked', 'credited') then 'booked'
         when lower(optimize_on) in ('value', 'pipeline') then 'value'
         when lower(optimize_on) in ('platform', 'vendor', 'post_click', 'leads') then 'platform'
         else raise_error('optimize_on must be booked, value or platform') end as obj
  from st
),
p0 as (
  select p.*,
         case when p.obj = 'value' and coalesce((select sum(booked_value) from {{catalog}}.{{schema}}.campaign_economics where reliable), 0) <= 0
              then raise_error("no booked value in the input; use optimize_on => 'booked'") end as value_ok
  from params p
),
c as (
  select g.campaign_id, g.channel, g.spend as s0, g.booked_conversions as cr0, coalesce(g.booked_value, 0) as v0,
         case p.obj when 'platform' then g.platform_conversions when 'value' then g.booked_value else g.booked_conversions end as c0
  from {{catalog}}.{{schema}}.campaign_economics g cross join p0 p
  where g.reliable and p.value_ok is null
),
budget as (
  select sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget, 0) as total,
         case when sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget, 0) > sum(c.s0) * max(p.hi) + 1e-6
                or sum(c.s0) + coalesce(extra_pct * sum(c.s0), extra_budget, 0) < sum(c.s0) * max(p.lo) - 1e-6
              then raise_error(concat('budget is outside what the caps allow: total spend must stay between $',
                                      format_number(sum(c.s0) * max(p.lo), 0), ' and $', format_number(sum(c.s0) * max(p.hi), 0),
                                      ' (current $', format_number(sum(c.s0), 0), ')'))
         end as check_ok
  from c cross join params p
),
-- Marginal return range over campaigns with a positive objective count:
-- lowest at max spend, highest at min spend (floored at 1% of current spend).
lam_range as (
  select min(p.b * c.c0 / c.s0 * pow(p.hi, p.b - 1)) / 2 as lam_min,
         max(p.b * c.c0 / c.s0 * pow(greatest(p.lo, 0.01), p.b - 1)) * 2 as lam_max
  from c cross join params p
  where c.c0 > 0
),
grid as (
  select id as gi, exp(ln(r.lam_min) + (ln(r.lam_max) - ln(r.lam_min)) * id / 6000) as lam
  from range(6001) cross join lam_range r
),
-- A campaign whose objective count is 0 goes to min_scale.
alloc as (
  select g.gi, c.campaign_id,
         least(greatest(c.s0 * pow(greatest(p.b * c.c0, 0) / (g.lam * c.s0), 1 / (1 - p.b)), p.lo * c.s0), p.hi * c.s0) as s
  from grid g cross join c cross join params p
),
totals as (select gi, sum(s) as t from alloc group by gi),
-- lam rises with the grid index gi and total spend falls. gi_a is the last grid point at or above budget,
-- gi_b the first at or below.
bracket as (
  select max(gi) filter (where t >= b.total) as gi_a,
         min(gi) filter (where t <= b.total) as gi_b
  from totals cross join budget b
  where b.check_ok is null
),
br as (
  select k.gi_a, k.gi_b, ta.t as t_a, tb.t as t_b, b.total
  from bracket k cross join budget b
  join totals ta on ta.gi = k.gi_a
  join totals tb on tb.gi = k.gi_b
),
-- Each side is filtered to its bracket point before the two allocations are joined.
pa as (select br.*, a.campaign_id, a.s from br join alloc a on a.gi = br.gi_a),
pb as (select bb.campaign_id, bb.s from br join alloc bb on bb.gi = br.gi_b),
plan as (
  select pa.campaign_id,
         pa.s + case when pa.t_a = pa.t_b then 0 else (pa.t_a - pa.total) / (pa.t_a - pa.t_b) end * (pb.s - pa.s) as s1
  from pa join pb using (campaign_id)
)
select c.campaign_id, c.channel,
       round(c.s0, 2)                                   as spend_before,
       round(pl.s1, 2)                                  as spend_after,
       round(pl.s1 - c.s0, 2)                           as spend_change,
       round(c.cr0, 1)                                  as booked_before,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b), 1)         as booked_after,
       round(c.cr0 * pow(pl.s1 / c.s0, p.b) - c.cr0, 1) as booked_change,
       round(pl.s1 / nullif(p.b * c.cr0 * pow(pl.s1 / c.s0, p.b), 0), 2) as marginal_cpa_after,
       round(c.v0, 0)                                   as value_before,
       round(c.v0 * pow(pl.s1 / c.s0, p.b), 0)          as value_after,
       round(c.v0 * pow(pl.s1 / c.s0, p.b) - c.v0, 0)   as value_change,
       case when pl.s1 >= p.hi * c.s0 * (1 - 1e-6) then 'at_max'
            when pl.s1 <= p.lo * c.s0 * (1 + 1e-6) then 'at_min'
            else 'inside' end                           as cap_status
from c join plan pl using (campaign_id) cross join params p;


create or replace function {{catalog}}.{{schema}}.budget_summary(
  extra_budget DOUBLE DEFAULT 0      COMMENT 'Dollars to add (positive) or remove (negative) on top of current spend of the reliable campaigns.',
  elasticity   DOUBLE DEFAULT 0.5    COMMENT 'Diminishing-returns exponent b, between 0.1 and 0.9. 0.5 is the central case. NULL = 0.5.',
  max_scale    DOUBLE DEFAULT 1.5    COMMENT 'Largest allowed spend as a multiple of current spend. NULL = 1.5.',
  min_scale    DOUBLE DEFAULT 0.5    COMMENT 'Smallest allowed spend as a multiple of current spend. NULL = 0.5.',
  optimize_on  STRING DEFAULT NULL   COMMENT 'What this plan maximizes: NULL or primary (run_settings.primary_outcome), booked, value or platform.',
  extra_pct    DOUBLE DEFAULT NULL   COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%. When set, it replaces extra_budget.',
  score_on     STRING DEFAULT NULL   COMMENT 'Unit the plan is judged in: NULL or primary (run_settings.primary_outcome), booked or value. platform is not allowed.'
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
with st as (select primary_outcome from {{catalog}}.{{schema}}.run_settings),
sc as (
  select case when lower(coalesce(score_on, 'primary')) = 'primary' then st.primary_outcome
              when lower(score_on) in ('booked', 'credited') then 'booked'
              when lower(score_on) in ('value', 'pipeline') then 'value'
              else raise_error('score_on must be booked or value') end as unit,
         case when lower(coalesce(optimize_on, 'primary')) = 'primary' then st.primary_outcome
              when lower(optimize_on) in ('booked', 'credited') then 'booked'
              when lower(optimize_on) in ('value', 'pipeline') then 'value'
              when lower(optimize_on) in ('platform', 'vendor', 'post_click', 'leads') then 'platform'
              else raise_error('optimize_on must be booked, value or platform') end as obj
  from st
),
this     as (select * from {{catalog}}.{{schema}}.plan_budget(extra_budget, elasticity, max_scale, min_scale, optimize_on, extra_pct)),
this_reb as (select * from {{catalog}}.{{schema}}.plan_budget(0, elasticity, max_scale, min_scale, optimize_on, NULL)),
ref      as (select * from {{catalog}}.{{schema}}.plan_budget(extra_budget, elasticity, max_scale, min_scale, coalesce(score_on, 'primary'), extra_pct)),
ref_reb  as (select * from {{catalog}}.{{schema}}.plan_budget(0, elasticity, max_scale, min_scale, coalesce(score_on, 'primary'), NULL)),
t  as (select sum(spend_before) sb, sum(spend_after) sa, sum(booked_before) b0, sum(booked_after) b1, sum(value_before) v0, sum(value_after) v1,
              sum(greatest(spend_before - spend_after, 0)) moved, count_if(spend_change > 1) up, count_if(spend_change < -1) down,
              count_if(cap_status = 'at_max') at_max, count_if(cap_status = 'at_min') at_min from this),
tr as (select sum(booked_after) b1, sum(value_after) v1 from this_reb),
r  as (select sum(booked_after) b1, sum(value_after) v1 from ref),
rr as (select sum(booked_after) b1, sum(value_after) v1 from ref_reb),
s as (
  select sc.obj, sc.unit, t.*,
         case sc.unit when 'value' then t.v0 else t.b0 end as score_today,
         case sc.unit when 'value' then t.v1 else t.b1 end as score_this,
         case sc.unit when 'value' then tr.v1 else tr.b1 end as score_this_reb,
         case sc.unit when 'value' then r.v1 else r.b1 end as score_ref,
         case sc.unit when 'value' then rr.v1 else rr.b1 end as score_ref_reb,
         tr.b1 as booked_this_reb, tr.v1 as value_this_reb
  from t cross join tr cross join r cross join rr cross join sc
)
select obj, unit,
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
