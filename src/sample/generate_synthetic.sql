-- Synthetic sample data with planted answers, so the accelerator runs anywhere and its tests can check
-- that the pipeline recovers what was planted. Deterministic: pseudo-random draws come from xxhash64, not rand().
--
-- Planted per campaign: channel, daily base spend, platform CPA, response exponent b (true_b),
-- and the share of platform-reported conversions that show up in the books (true_booked_share).
-- Daily spend varies around its base by random budget tests (exogenous), which is what makes b recoverable.
-- Real spend is usually not exogenous: it rises on high-demand days, so a naive fit on real data overstates b.

create or replace table {{catalog}}.{{schema}}.sample_ground_truth
comment 'Synthetic data only: the parameters planted per campaign. Used by tests, never by the analysis.'
as
with c as (
  select id + 1 as n,
         concat('S', lpad(cast(id + 1 as string), 3, '0')) as campaign_id,
         (abs(xxhash64(id, 'u1')) % 1000000) / 1e6 as u1,
         (abs(xxhash64(id, 'u2')) % 1000000) / 1e6 as u2,
         (abs(xxhash64(id, 'u3')) % 1000000) / 1e6 as u3,
         (abs(xxhash64(id, 'u4')) % 1000000) / 1e6 as u4,
         (abs(xxhash64(id, 'u5')) % 1000000) / 1e6 as u5
  from range(120)
)
select
  campaign_id,
  element_at(array('Search', 'Social', 'Display', 'Video'), cast(floor(u1 * 4) as int) + 1)             as channel,
  round(200 * pow(15, u2), 2)                                                                        as base_daily_spend,   -- $200 to $3,000 a day
  round(20 * pow(7.5, u3), 2)                                                                        as platform_cpa_at_base, -- $20 to $150
  round(0.3 + 0.5 * u4, 3)                                                                           as true_b,
  round(least(0.98, greatest(0.15,
        case element_at(array('Search', 'Social', 'Display', 'Video'), cast(floor(u1 * 4) as int) + 1)
             when 'Search' then 0.85 when 'Social' then 0.55 when 'Display' then 0.35 else 0.45 end
        + (u5 - 0.5) * 0.3)), 3)                                                                     as true_booked_share
from c;

create or replace table {{catalog}}.{{schema}}.input_spend
comment 'Input contract: one row per campaign per day. Synthetic sample.'
as
with d as (
  select g.*, date_add(date'2026-07-01', cast(day.id as int)) as date,
         -- Box-Muller normal from two hash uniforms; budget tests move daily spend by about +-35%
         sqrt(-2 * ln(greatest((abs(xxhash64(g.campaign_id, day.id, 's1')) % 1000000) / 1e6, 1e-6)))
           * cos(2 * pi() * (abs(xxhash64(g.campaign_id, day.id, 's2')) % 1000000) / 1e6) as z
  from {{catalog}}.{{schema}}.sample_ground_truth g cross join range(90) day
)
select campaign_id, channel, date, round(base_daily_spend * exp(0.35 * z), 2) as spend
from d;

create or replace table {{catalog}}.{{schema}}.input_platform_conversions
comment 'Input contract: conversions the ad platform reports, per campaign per day. Synthetic sample.'
as
with d as (
  select s.campaign_id, s.date, s.spend, g.base_daily_spend, g.platform_cpa_at_base, g.true_b,
         sqrt(-2 * ln(greatest((abs(xxhash64(s.campaign_id, s.date, 'p1')) % 1000000) / 1e6, 1e-6)))
           * cos(2 * pi() * (abs(xxhash64(s.campaign_id, s.date, 'p2')) % 1000000) / 1e6) as z
  from {{catalog}}.{{schema}}.input_spend s join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
),
e as (
  select *, (base_daily_spend / platform_cpa_at_base) * pow(spend / base_daily_spend, true_b) as expected
  from d
)
-- Count noise roughly Poisson-sized, floored at zero.
select campaign_id, date, round(greatest(expected + sqrt(expected) * z, 0), 2) as conversions, cast(null as double) as value
from e;

create or replace table {{catalog}}.{{schema}}.input_booked_conversions
comment 'Input contract: conversions the advertiser books (CRM, orders, finance), credited to each campaign per day. Synthetic sample.'
as
select p.campaign_id, p.date,
       round(p.conversions * g.true_booked_share
             * (0.9 + 0.2 * (abs(xxhash64(p.campaign_id, p.date, 'b1')) % 1000000) / 1e6), 2) as conversions,
       cast(null as double) as value
from {{catalog}}.{{schema}}.input_platform_conversions p
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id);
