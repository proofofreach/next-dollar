-- Core model. Reads only the input contract:
--   input_spend(campaign_id, channel, date, spend)
--   input_platform_conversions(campaign_id, date, conversions, value)
--   input_booked_conversions(campaign_id, date, conversions, value), read through input_booked_mapped
-- "Platform" = what the ad platform reports. "Booked" = what the advertiser's own books credit to the campaign.
-- primary_outcome and maturity_days are read from readiness_measures, which resolves 'auto' (src/readiness/10_gate.sql).
-- Booked outcomes arrive late. The newest maturity_days days are kept in campaign_daily (mature = false)
-- but left out of campaign_economics, the metric view and all plans.
-- Booked outcomes are joined through the approved campaign map (src/mapping/10_map.sql). Unmapped booked rows are left
-- out and listed in unmatched_campaigns.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table campaign_daily (
  campaign_id, channel, date, spend, platform_conversions, booked_conversions, booked_value, mature,
  days_before_last_day comment "0 = the last day in the data. Use this for 'the last N days', never today's date."
)
comment 'One row per campaign per day: spend, platform-reported conversions, booked conversions and booked value. All days are kept; mature = false marks the newest maturity_days days, whose booked outcomes are not complete. days_before_last_day = 0 is the last day in the data. Booked outcomes are joined through the approved campaign map. Unmapped booked rows are left out and listed in unmatched_campaigns.'
as
with keys as (
  select campaign_id, date from input_spend
  union select campaign_id, date from input_platform_conversions
  union select campaign_id, date from (select * from input_booked_mapped where campaign_id is not null)
),
ch as (select campaign_id, max(channel) as channel from input_spend group by all),
s as (select campaign_id, date, sum(spend) as spend from input_spend group by all),
p as (select campaign_id, date, sum(conversions) as conversions from input_platform_conversions group by all),
b as (select campaign_id, date, sum(conversions) as conversions, sum(value) as value from (select * from input_booked_mapped where campaign_id is not null) group by all),
-- The last day in any input. (Criteo dates conversions after the last spend day; they must stay in.)
last_day as (select max(date) as d from keys)
select k.campaign_id, coalesce(ch.channel, 'Unknown') as channel, k.date,
       coalesce(s.spend, 0)       as spend,
       coalesce(p.conversions, 0) as platform_conversions,
       coalesce(b.conversions, 0) as booked_conversions,
       cast(coalesce(b.value, 0) as double) as booked_value,
       k.date <= date_sub(last_day.d, (select maturity_days from readiness_measures)) as mature,
       datediff(last_day.d, k.date) as days_before_last_day
from keys k
cross join last_day
left join ch using (campaign_id)
left join s using (campaign_id, date)
left join p using (campaign_id, date)
left join b using (campaign_id, date);

create or replace table run_settings
comment 'One row: the settings of this build. primary_outcome = what plans optimize and score on by default (booked or value). Budgets and outcomes everywhere are totals for the mature window: period_days days with spend, ending mature_through. The newest maturity_days days are left out. currency = the ISO 4217 code of spend and booked value, or none for unitless cost. primary_outcome_source and maturity_source say whether the value was set or detected (auto).'
as
with d as (
  select max(date) as as_of_date,
         max(date) filter (where mature and spend > 0) as mature_through,
         count(distinct date) filter (where mature and spend > 0) as period_days,
         sum(booked_value) as total_value
  from campaign_daily
)
select
  case when m.primary_outcome not in ('booked', 'value') then raise_error('primary_outcome must be booked, value or auto')
       when m.primary_outcome = 'value' and coalesce(d.total_value, 0) = 0
         then raise_error('primary_outcome is value but the booked table has no value; set primary_outcome=booked or auto')
       else m.primary_outcome end as primary_outcome,
  m.maturity_days,
  d.as_of_date, d.mature_through, cast(d.period_days as int) as period_days,
  {{platform_label}} as platform_label, {{booked_label}} as booked_label, {{value_label}} as value_label,
  case when {{currency}} rlike '^([A-Za-z]{3}|none)$' then {{currency}} else raise_error('currency must be an ISO 4217 code such as USD, or none') end as currency,
  m.primary_outcome_source, m.maturity_source
from d cross join readiness_measures m;

create or replace table campaign_economics (
  campaign_id, channel, spend, platform_conversions, booked_conversions, booked_value, days,
  booked_share comment 'Booked / platform-reported conversions. Below 1 means the platform claims more than the books show.',
  cpa_platform, cpa_booked, value_per_dollar, value_per_booked, reliable, cpa_quartile_platform,
  cpa_quartile_booked comment '1 = cheapest quarter of reliable campaigns on booked CPA, 4 = most expensive.',
  cpa_rank_platform, cpa_rank_booked,
  value_quartile comment '1 = quarter of reliable campaigns with the most booked value per unit of spend, 4 = the least. NULL when there is no booked value.',
  value_rank
)
comment 'One row per campaign, totals over the mature window in run_settings (the newest maturity_days days are left out). cpa_platform uses platform-reported conversions; cpa_booked uses booked conversions; value_per_dollar uses booked value. reliable = at least 30 booked conversions; rankings and plans use reliable campaigns only.'
as
with a as (
  select campaign_id, max(channel) as channel,
         sum(spend) as spend, sum(platform_conversions) as platform_conversions, sum(booked_conversions) as booked_conversions,
         sum(booked_value) as booked_value,
         count(distinct date) as days
  from campaign_daily
  where mature
  group by all
),
m as (
  select a.*,
    booked_conversions / nullif(platform_conversions, 0) as booked_share,
    spend / nullif(platform_conversions, 0)              as cpa_platform,
    spend / nullif(booked_conversions, 0)                as cpa_booked,
    booked_value / nullif(spend, 0)                      as value_per_dollar,
    booked_value / nullif(booked_conversions, 0)         as value_per_booked,
    booked_conversions >= 30 and spend > 0               as reliable,
    sum(booked_value) over () > 0                        as has_value
  from a
)
select m.* except (has_value),
  case when reliable then ntile(4) over (partition by reliable order by cpa_platform) end as cpa_quartile_platform,
  case when reliable then ntile(4) over (partition by reliable order by cpa_booked)   end as cpa_quartile_booked,
  case when reliable then rank()   over (partition by reliable order by cpa_platform) end as cpa_rank_platform,
  case when reliable then rank()   over (partition by reliable order by cpa_booked)   end as cpa_rank_booked,
  case when reliable and has_value then ntile(4) over (partition by reliable order by value_per_dollar desc) end as value_quartile,
  case when reliable and has_value then rank()   over (partition by reliable order by value_per_dollar desc) end as value_rank
from m;


create or replace view attribution_swing
comment 'Reliable campaigns ranked two ways: on the platform count and on the books (booked CPA, and booked value per unit of spend when there is value). Mature window only.'
as
select campaign_id, channel, spend, platform_conversions, booked_conversions, booked_share,
       cpa_platform, cpa_booked, cpa_quartile_platform, cpa_quartile_booked,
       cpa_rank_platform, cpa_rank_booked,
       cpa_quartile_booked - cpa_quartile_platform as quartile_shift,
       case when cpa_quartile_booked > cpa_quartile_platform then 'Looks better in platform report'
            when cpa_quartile_booked < cpa_quartile_platform then 'Looks worse in platform report'
            else 'Same in both' end as verdict,
       booked_value, value_per_dollar, value_quartile, value_rank,
       value_quartile - cpa_quartile_platform as quartile_shift_value,
       case when value_quartile is null then null
            when value_quartile > cpa_quartile_platform then 'Looks better on platform count than on booked value'
            when value_quartile < cpa_quartile_platform then 'Looks worse on platform count than on booked value'
            else 'Same in both' end as verdict_value
from campaign_economics
where reliable;

