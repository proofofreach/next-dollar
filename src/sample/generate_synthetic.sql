-- Synthetic B2B sample with planted answers, so the accelerator runs anywhere and its tests can check
-- that the pipeline recovers what was planted. Deterministic: pseudo-random draws come from xxhash64, not rand().
--
-- Story: 80 campaigns in 5 channels for 180 days (2026-04-01 to 2026-09-27). The platforms report leads.
-- The books show sales-accepted opportunities (SAOs) and their pipeline dollars, dated by the lead's day.
-- Opportunities arrive up to 45 days after the lead, so the newest 45 days are incomplete.
-- Content Syndication is the planted trap: the cheapest leads and the least pipeline per dollar.
-- Counts are fractional. This is a simplification; dashboards round aggregates to whole numbers.
--
-- Planted per campaign: channel, daily base spend, cost per lead at base spend, response exponent (true_b),
-- lead-to-SAO rate (true_booked_share), pipeline per SAO (true_value_per_booked) and u7 (used by a truth-scoring world).
-- Daily spend varies around its base by random budget tests (unrelated to demand), which is what makes b recoverable.

create or replace table {{catalog}}.{{schema}}.sample_ground_truth
comment 'Synthetic data only: the parameters planted per campaign. Used by tests and truth scoring, never by the analysis.'
as
with ch as (
  select * from values
    (0, 'Paid Search',         'PS', 180.0, 0.14, 38000.0),
    (1, 'LinkedIn',            'LI', 260.0, 0.12, 52000.0),
    (2, 'Content Syndication', 'CS',  55.0, 0.02, 22000.0),
    (3, 'Review Sites',        'RS', 220.0, 0.18, 45000.0),
    (4, 'Webinars',            'WB', 120.0, 0.07, 30000.0)
  as t(channel_idx, channel, prefix, cpl_median, sao_rate_median, value_per_sao_median)
)
select concat(ch.prefix, '-', lpad(cast(floor(r.id / 5) + 1 as string), 2, '0')) as campaign_id, ch.channel,
       round(600 * pow(4000 / 600.0, (abs(xxhash64(r.id, 'u2')) % 1000000) / 1e6), 2) as base_daily_spend,
       round(ch.cpl_median * (0.7 + 0.6 * (abs(xxhash64(r.id, 'u3')) % 1000000) / 1e6), 2) as platform_cpa_at_base,
       round(0.3 + 0.5 * (abs(xxhash64(r.id, 'u4')) % 1000000) / 1e6, 3) as true_b,
       round(ch.sao_rate_median * (0.7 + 0.6 * (abs(xxhash64(r.id, 'u5')) % 1000000) / 1e6), 4) as true_booked_share,
       round(ch.value_per_sao_median * (0.7 + 0.6 * (abs(xxhash64(r.id, 'u6')) % 1000000) / 1e6), 0) as true_value_per_booked,
       (abs(xxhash64(r.id, 'u7')) % 1000000) / 1e6 as u7
from range(80) r join ch on ch.channel_idx = r.id % 5;

create or replace table {{catalog}}.{{schema}}.input_spend
comment 'Input contract: spend per campaign per day. Synthetic B2B sample.'
as
select g.campaign_id, g.channel,
       date_add(date'2026-04-01', cast(d.id as int)) as date,
       round(g.base_daily_spend * exp(0.35 * sqrt(-2 * ln(greatest((abs(xxhash64(g.campaign_id, d.id, 's1')) % 1000000) / 1e6, 1e-6)))
             * cos(2 * pi() * (abs(xxhash64(g.campaign_id, d.id, 's2')) % 1000000) / 1e6)), 2) as spend
from {{catalog}}.{{schema}}.sample_ground_truth g cross join range(180) d;

create or replace table {{catalog}}.{{schema}}.input_platform_conversions
comment 'Input contract: leads the ad platforms report, per campaign per day. Synthetic B2B sample; counts are fractional.'
as
with s as (
  select s.campaign_id, s.date, s.spend, g.base_daily_spend, g.platform_cpa_at_base, g.true_b
  from {{catalog}}.{{schema}}.input_spend s join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
)
select s.campaign_id, s.date,
       round((s.base_daily_spend / s.platform_cpa_at_base) * pow(s.spend / s.base_daily_spend, s.true_b)
             * exp(0.25 * sqrt(-2 * ln(greatest((abs(xxhash64(s.campaign_id, s.date, 'p1')) % 1000000) / 1e6, 1e-6)))
                   * cos(2 * pi() * (abs(xxhash64(s.campaign_id, s.date, 'p2')) % 1000000) / 1e6) - 0.03125), 3) as conversions,
       cast(null as double) as value
from s;

create or replace table {{catalog}}.{{schema}}.input_booked_conversions
comment 'Input contract: sales-accepted opportunities (conversions) and their pipeline dollars (value), dated by the lead day. Opportunities arrive up to 45 days after the lead, so the newest days are incomplete. Synthetic B2B sample.'
as
with b as (
  select p.campaign_id, p.date, g.true_value_per_booked,
         round(p.conversions * g.true_booked_share * (0.8 + 0.4 * (abs(xxhash64(p.campaign_id, p.date, 'b1')) % 1000000) / 1e6)
               * least(1.0, (179 - datediff(p.date, date'2026-04-01')) / 45.0), 4) as conversions
  from {{catalog}}.{{schema}}.input_platform_conversions p
  join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
)
select b.campaign_id, b.date, b.conversions,
       round(b.conversions * b.true_value_per_booked * (0.7 + 0.6 * (abs(xxhash64(b.campaign_id, b.date, 'v1')) % 1000000) / 1e6), 2) as value
from b;
