-- Core model. Reads only the input contract:
--   input_spend(campaign_id, channel, date, spend)
--   input_platform_conversions(campaign_id, date, conversions, value)
--   input_booked_conversions(campaign_id, date, conversions, value)
-- "Platform" = what the ad platform reports. "Booked" = what the advertiser's own books credit to the campaign.

create or replace table {{catalog}}.{{schema}}.campaign_daily
comment 'One row per campaign per day: spend, platform-reported conversions, booked conversions. Built from the input_* tables.'
as
with keys as (
  select campaign_id, date from {{catalog}}.{{schema}}.input_spend
  union select campaign_id, date from {{catalog}}.{{schema}}.input_platform_conversions
  union select campaign_id, date from {{catalog}}.{{schema}}.input_booked_conversions
),
ch as (select campaign_id, max(channel) as channel from {{catalog}}.{{schema}}.input_spend group by all),
s as (select campaign_id, date, sum(spend) as spend from {{catalog}}.{{schema}}.input_spend group by all),
p as (select campaign_id, date, sum(conversions) as conversions from {{catalog}}.{{schema}}.input_platform_conversions group by all),
b as (select campaign_id, date, sum(conversions) as conversions from {{catalog}}.{{schema}}.input_booked_conversions group by all)
select k.campaign_id, coalesce(ch.channel, 'Unknown') as channel, k.date,
       coalesce(s.spend, 0)       as spend,
       coalesce(p.conversions, 0) as platform_conversions,
       coalesce(b.conversions, 0) as booked_conversions
from keys k
left join ch using (campaign_id)
left join s using (campaign_id, date)
left join p using (campaign_id, date)
left join b using (campaign_id, date);

create or replace table {{catalog}}.{{schema}}.campaign_economics
comment 'One row per campaign. cpa_platform uses platform-reported conversions; cpa_booked uses booked conversions. reliable = at least 30 booked conversions; rankings, reallocation and the optimizer use reliable campaigns only.'
as
with a as (
  select campaign_id, max(channel) as channel,
         sum(spend) as spend, sum(platform_conversions) as platform_conversions, sum(booked_conversions) as booked_conversions,
         count(distinct date) as days
  from {{catalog}}.{{schema}}.campaign_daily group by all
),
m as (
  select a.*,
    booked_conversions / nullif(platform_conversions, 0) as booked_share,
    spend / nullif(platform_conversions, 0)              as cpa_platform,
    spend / nullif(booked_conversions, 0)                as cpa_booked,
    booked_conversions >= 30 and spend > 0               as reliable
  from a
)
select m.*,
  case when reliable then ntile(4) over (partition by reliable order by cpa_platform) end as cpa_quartile_platform,
  case when reliable then ntile(4) over (partition by reliable order by cpa_booked)   end as cpa_quartile_booked,
  case when reliable then rank()   over (partition by reliable order by cpa_platform) end as cpa_rank_platform,
  case when reliable then rank()   over (partition by reliable order by cpa_booked)   end as cpa_rank_booked
from m;

alter table {{catalog}}.{{schema}}.campaign_economics alter column booked_share comment 'Booked / platform-reported conversions. Below 1 means the platform claims more than the books show.';
alter table {{catalog}}.{{schema}}.campaign_economics alter column cpa_quartile_booked comment '1 = cheapest quarter of reliable campaigns on booked CPA, 4 = most expensive.';

create or replace view {{catalog}}.{{schema}}.attribution_swing
comment 'Reliable campaigns whose CPA quartile changes between the platform view and the booked view.'
as
select campaign_id, channel, spend, platform_conversions, booked_conversions, booked_share,
       cpa_platform, cpa_booked, cpa_quartile_platform, cpa_quartile_booked,
       cpa_rank_platform, cpa_rank_booked,
       cpa_quartile_booked - cpa_quartile_platform as quartile_shift,
       case when cpa_quartile_booked > cpa_quartile_platform then 'Looks better in platform report'
            when cpa_quartile_booked < cpa_quartile_platform then 'Looks worse in platform report'
            else 'Same in both' end as verdict
from {{catalog}}.{{schema}}.campaign_economics
where reliable;
