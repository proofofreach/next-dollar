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
--
-- Campaign IDs: 16 of the 80 campaigns (20%) carry a different ID in the CRM, with a CRM-style name, and four CRM
-- campaigns have no ad campaign (an event, outbound, partner referrals, a customer webinar). The booked table uses the
-- CRM's IDs. Booked values are hashed on the ad-platform ID, so every number is the same as before the renaming.
-- With sample_defects = 'mapping' (the demo) a seeded campaign_map links the 16 back, so the model's numbers do not
-- change. With sample_defects = 'all' (the messy gate test) there is no seed map and seven more defects are planted
-- (D1-D7 in docs/readiness.md); the readiness gate must stop that build.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table sample_ground_truth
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

create or replace table sample_campaign_names
comment 'Synthetic data only: each campaign name on both sides (ad platform and CRM) and its planted CRM ID. Source of input_source_campaigns, input_crm_campaigns and sample_mapping_truth.'
as
with ch as (
  select * from values
    (0, 'Paid Search', 'PS', 'Google Ads'), (1, 'LinkedIn', 'LI', 'LinkedIn Ads'), (2, 'Content Syndication', 'CS', 'Content Synd'),
    (3, 'Review Sites', 'RS', 'G2 and Capterra'), (4, 'Webinars', 'WB', 'Webinar Program')
  as t(channel_idx, channel, prefix, channel_alias)
),
th as (
  select * from values
    (0, 'Brand', 'Brand'), (1, 'Competitor Conquest', 'Comp Conq'), (2, 'ABM Tier 1', 'ABM T1'), (3, 'ABM Tier 2', 'ABM T2'),
    (4, 'Retargeting', 'RTG'), (5, 'Pricing Page', 'Pricing'), (6, 'Demo Request', 'Demo Req'), (7, 'Free Trial', 'Trial'),
    (8, 'Analyst Report', 'Analyst Rpt'), (9, 'ROI Calculator', 'ROI Calc'), (10, 'Customer Stories', 'Cust Stories'),
    (11, 'Product Launch', 'Launch'), (12, 'Security Buyers', 'SecOps'), (13, 'Finance Buyers', 'FinOps'), (14, 'Data Leaders', 'Data Ldrs'),
    (15, 'Enterprise Expansion', 'Ent Exp')
  as t(k, theme, theme_short)
),
rg as (
  select * from values
    (0, 'NA', 'North America'), (1, 'EMEA', 'Europe'), (2, 'APAC', 'Asia Pacific'), (3, 'UK', 'United Kingdom'), (4, 'DACH', 'Germany'),
    (5, 'LATAM', 'Latin America')
  as t(region_idx, region, region_long)
),
c as (
  select r.id as n, cast(floor(r.id / 5) as int) as k, ch.channel, ch.prefix, ch.channel_alias,
         cast(abs(xxhash64(r.id, 'u8')) % 6 as int) as region_idx,
         concat(ch.prefix, '-', lpad(cast(floor(r.id / 5) + 1 as string), 2, '0')) as campaign_id
  from range(80) r join ch on ch.channel_idx = r.id % 5
),
s as (
  select c.*, th.theme, th.theme_short, rg.region, rg.region_long,
         concat(c.channel, ' | ', th.theme, ' | ', rg.region, ' | 2026') as source_name,
         lower(regexp_replace(concat(c.prefix, ' ', th.theme, ' ', rg.region, ' 2026'), '[^A-Za-z0-9]+', '_')) as source_utm,
         c.n % 5 = c.k % 5 as mismatched
  from c join th using (k) join rg using (region_idx)
)
select n, k, campaign_id, channel, prefix, channel_alias, theme, theme_short, region_idx, region, region_long,
       element_at(array('NA', 'EMEA', 'APAC', 'UK', 'DACH', 'LATAM'), (region_idx + 1) % 6 + 1) as next_region,
       source_name, source_utm, mismatched,
       case when mismatched then k % 4 end as variant,
       case when mismatched then concat('701', upper(substr(sha2(campaign_id, 256), 1, 12))) else campaign_id end as crm_campaign_id,
       case when not mismatched then source_name
            when k % 4 = 0 then concat('FY26 ', region_long, ' - ', theme_short, ' (', prefix, ')')
            when k % 4 = 1 then lower(regexp_replace(concat(prefix, ' ', theme, ' ', region, ' q2'), '[^A-Za-z0-9]+', '-'))
            when k % 4 = 2 then concat(theme, ' Campaign ', channel_alias, ' ', region_long)
            else concat(left(source_name, 22), '(legacy)') end as crm_name,
       case when not mismatched or k % 4 = 2 then source_utm end as crm_utm
from s;

create or replace table input_source_campaigns
comment 'Optional input: the ad-platform campaign list. Synthetic B2B sample: the 80 campaigns, plus four paused campaigns with no spend that look like four of them.'
as
select campaign_id, source_name as campaign_name, channel, 'ENABLED' as status, source_utm as utm_campaign
from sample_campaign_names
union all
select concat(prefix, '-P', cast(k div 4 + 1 as string)), concat(channel, ' | ', theme, ' | ', next_region, ' | 2026'), channel, 'PAUSED',
       lower(regexp_replace(concat(prefix, ' ', theme, ' ', next_region, ' 2026'), '[^A-Za-z0-9]+', '_'))
from sample_campaign_names
where mismatched and k in (0, 4, 8, 12);

create or replace table input_crm_campaigns
comment 'Optional input: the CRM campaign list. Synthetic B2B sample: the 80 paid campaigns (16 with a CRM-style ID and name) and four CRM campaigns with no ad campaign.'
as
select crm_campaign_id, crm_name as crm_campaign_name, 'Paid' as campaign_type, crm_utm as utm_campaign
from sample_campaign_names
union all
select concat('701', upper(substr(sha2(name, 256), 1, 12))), name, campaign_type, cast(null as string)
from values ('Tradeshow | SaaStr Annual 2026', 'Event'), ('SDR Outbound | Q2 Sequences', 'Outbound'),
            ('Partner Referral | Systems Integrators', 'Partner'), ('Customer Webinar | Roadmap Update', 'Customer') as t(name, campaign_type);

create or replace table sample_mapping_truth
comment 'Synthetic data only: the planted link between CRM and ad-platform campaign IDs. Used by tests, never by the analysis.'
as
select crm_campaign_id, campaign_id as source_campaign_id, variant, case when mismatched then 'mismatched' else 'exact' end as kind
from sample_campaign_names
union all
select crm_campaign_id, cast(null as string), cast(null as int), 'crm_only'
from input_crm_campaigns
where campaign_type <> 'Paid';

-- Keep this DDL identical to the one in src/mapping/10_map.sql.
create table if not exists campaign_map (
  crm_campaign_id STRING NOT NULL COMMENT 'The campaign ID in input_booked_conversions.',
  source_campaign_id STRING COMMENT 'The campaign ID in input_spend. NULL means reviewed: no ad campaign (events, outbound).',
  method STRING NOT NULL COMMENT 'manual, seed, lexical, ai_similarity, vector_search, not_paid, or auto_<method>.',
  confidence DOUBLE COMMENT 'Confidence of the proposal that was approved. NULL for manual and not_paid.',
  approved_by STRING NOT NULL COMMENT 'current_user() of the approver, demo_seed, or auto:threshold=<x>.',
  approved_at TIMESTAMP NOT NULL COMMENT 'When it was approved.',
  note STRING COMMENT 'Free text.'
)
comment 'Approved links from a CRM campaign ID to an ad-platform campaign ID. Only rows in this table change which booked outcomes count. Proposals live in campaign_map_proposals.';

-- The demo seed reset: the only delete on campaign_map in this project. Rows approved by a person are kept.
delete from campaign_map where approved_by = 'demo_seed';

insert into campaign_map
select crm_campaign_id, campaign_id, 'seed', 1.0D, 'demo_seed', timestamp'2026-09-28 00:00:00',
       'Seeded so the demo numbers match the planted data. The proposal step re-derives these links.'
from sample_campaign_names
where mismatched and {{sample_defects}} = 'mapping';

create or replace table input_spend
comment 'Input contract: spend per campaign per day. Synthetic B2B sample.'
as
select g.campaign_id, g.channel,
       date_add(date'2026-04-01', cast(d.id as int)) as date,
       round(g.base_daily_spend * exp(0.35 * sqrt(-2 * ln(greatest((abs(xxhash64(g.campaign_id, d.id, 's1')) % 1000000) / 1e6, 1e-6)))
             * cos(2 * pi() * (abs(xxhash64(g.campaign_id, d.id, 's2')) % 1000000) / 1e6)), 2)
         -- D3 (messy only): negative spend on one day for three campaigns.
         * case when {{sample_defects}} = 'all' and d.id = 10 and g.campaign_id in ('PS-01', 'LI-01', 'RS-01') then -1 else 1 end as spend
from sample_ground_truth g cross join range(180) d
-- D2 (messy only): no rows for day index 60 to 80. D5: three campaigns stop after day index 120.
where not ({{sample_defects}} = 'all' and (d.id between 60 and 80 or (d.id > 120 and g.campaign_id in ('WB-02', 'CS-03', 'PS-04'))));

create or replace table input_platform_conversions
comment 'Input contract: leads the ad platforms report, per campaign per day. Synthetic B2B sample; counts are fractional.'
as
with s as (
  -- abs() only matters for the negative-spend defect (messy); it keeps the planted lead counts finite.
  select s.campaign_id, s.date, case when {{sample_defects}} = 'all' then abs(s.spend) else s.spend end as spend,
         g.base_daily_spend, g.platform_cpa_at_base, g.true_b
  from input_spend s join sample_ground_truth g using (campaign_id)
)
select s.campaign_id, s.date,
       round((s.base_daily_spend / s.platform_cpa_at_base) * pow(s.spend / s.base_daily_spend, s.true_b)
             * exp(0.25 * sqrt(-2 * ln(greatest((abs(xxhash64(s.campaign_id, s.date, 'p1')) % 1000000) / 1e6, 1e-6)))
                   * cos(2 * pi() * (abs(xxhash64(s.campaign_id, s.date, 'p2')) % 1000000) / 1e6) - 0.03125), 3) as conversions,
       cast(null as double) as value
from s;

create or replace table input_booked_conversions
comment 'Input contract: sales-accepted opportunities (conversions) and their pipeline dollars (value), dated by the lead day, with the CRM campaign ID. Opportunities arrive up to 45 days after the lead, so the newest days are incomplete. Synthetic B2B sample.'
as
with b as (
  select p.campaign_id, p.date, g.true_value_per_booked,
         round(p.conversions * g.true_booked_share * (0.8 + 0.4 * (abs(xxhash64(p.campaign_id, p.date, 'b1')) % 1000000) / 1e6)
               -- D6 (messy only): leads from day index 100 on mature twice as slowly.
               * least(1.0, (179 - datediff(p.date, date'2026-04-01'))
                            / case when {{sample_defects}} = 'all' and datediff(p.date, date'2026-04-01') >= 100 then 90.0 else 45.0 end), 4) as conversions
  from input_platform_conversions p
  join sample_ground_truth g using (campaign_id)
  -- D7 (messy only): two campaigns have spend and no booked rows.
  where not ({{sample_defects}} = 'all' and p.campaign_id in ('LI-05', 'RS-07'))
),
-- Four CRM campaigns with no ad campaign (j = 0 to 3). D1 (messy only): four times the volume.
crm_only as (
  select t.j, concat('701', upper(substr(sha2(t.name, 256), 1, 12))) as campaign_id, d.id as d,
         round(case when {{sample_defects}} = 'all' then 4 else 1 end * 0.5 * (0.8 + 0.4 * (abs(xxhash64(t.j, d.id, 'x1')) % 1000000) / 1e6)
               * least(1.0, (179 - d.id) / case when {{sample_defects}} = 'all' and d.id >= 100 then 90.0 else 45.0 end), 4) as conversions
  from values (0, 'Tradeshow | SaaStr Annual 2026'), (1, 'SDR Outbound | Q2 Sequences'), (2, 'Partner Referral | Systems Integrators'),
              (3, 'Customer Webinar | Roadmap Update') as t(j, name)
  cross join range(180) d
)
-- Values are hashed on the ad-platform campaign ID, so they do not change when the CRM ID differs.
select n.crm_campaign_id as campaign_id, b.date, b.conversions,
       round(b.conversions * b.true_value_per_booked * (0.7 + 0.6 * (abs(xxhash64(b.campaign_id, b.date, 'v1')) % 1000000) / 1e6), 2) as value
from b
join sample_campaign_names n on n.campaign_id = b.campaign_id
union all
select o.campaign_id, date_add(date'2026-04-01', cast(o.d as int)), o.conversions,
       round(o.conversions * 40000 * (0.7 + 0.6 * (abs(xxhash64(o.j, o.d, 'x2')) % 1000000) / 1e6), 2)
from crm_only o
union all
-- D4 (messy only): five booked rows with no campaign ID.
select cast(null as string), date_add(date'2026-05-01', cast(r.id as int)), 1D, 30000D
from range(5) r
where {{sample_defects}} = 'all';

-- Connector-shaped views of the same data, for the setup agent (next_dollar_setup reads raw_% on the demo).
create or replace view raw_ads_campaign_stats
comment 'Synthetic B2B sample shaped like an ads connector table (campaign stats by day, cost in micros). For the setup agent.'
as
select s.campaign_id, n.campaign_name, s.channel as advertising_channel_type, s.date as segments_date,
       cast(round(s.spend * 1e6) as bigint) as metrics_cost_micros, p.conversions as metrics_conversions
from input_spend s
join input_source_campaigns n using (campaign_id)
left join input_platform_conversions p using (campaign_id, date);

create or replace view raw_crm_campaign
comment 'Synthetic B2B sample shaped like a CRM campaign object. For the setup agent.'
as
select crm_campaign_id as id, crm_campaign_name as name, campaign_type as type, utm_campaign as utm_campaign__c
from input_crm_campaigns;

create or replace view raw_crm_opportunity_daily
comment 'Synthetic B2B sample shaped like a CRM opportunity rollup by campaign and lead day. For the setup agent.'
as
select campaign_id as campaign_id__c, date as lead_created_date, conversions as sao_count, value as amount
from input_booked_conversions;
