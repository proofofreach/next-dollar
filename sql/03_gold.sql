-- Gold: campaign economics under both credit views, and a daily trend.
-- Spend is indexed: Criteo publishes cost in transformed units, so the 30-day total is rescaled to $1,000,000.
-- Ratios (CPA ranks, credit share) do not depend on the scale.

create or replace table workspace.next_dollar.campaign_economics_gold
comment 'One row per campaign. spend_usd is indexed (30-day total = $1M). cpa_post_click counts every conversion after a click; cpa_credited counts only conversions the advertiser credited to Criteo. reliable = at least 30 credited conversions.'
as
with spend as (
  select campaign_id,
         count(*)        as impressions,
         count_if(clicked) as clicks,
         sum(cost)       as cost_raw
  from workspace.next_dollar.impressions_silver group by all
),
scale as (select 1000000 / sum(cost_raw) as k from spend),
conv as (
  select campaign_id,
         sum(post_click_credit) as post_click_conversions,
         sum(credited_credit)   as credited_conversions
  from workspace.next_dollar.conversion_credit_silver group by all
),
base as (
  select
    s.campaign_id,
    concat('C', lpad(cast(row_number() over (order by s.cost_raw desc, s.campaign_id) as string), 3, '0')) as campaign,
    s.impressions, s.clicks,
    round(s.cost_raw * scale.k, 2)                             as spend_usd,
    coalesce(c.post_click_conversions, 0)                      as post_click_conversions,
    coalesce(c.credited_conversions, 0)                        as credited_conversions
  from spend s cross join scale left join conv c using (campaign_id)
),
metrics as (
  select *,
    clicks / impressions                                       as ctr,
    post_click_conversions / nullif(clicks, 0)                 as conversion_rate,
    credited_conversions / nullif(post_click_conversions, 0)   as credit_share,
    spend_usd / nullif(post_click_conversions, 0)              as cpa_post_click,
    spend_usd / nullif(credited_conversions, 0)                as cpa_credited,
    credited_conversions >= 30                                 as reliable
  from base
)
select m.*,
  case when reliable then ntile(4) over (partition by reliable order by cpa_post_click) end as cpa_quartile_post_click,
  case when reliable then ntile(4) over (partition by reliable order by cpa_credited)   end as cpa_quartile_credited,
  case when reliable then rank()   over (partition by reliable order by cpa_post_click) end as cpa_rank_post_click,
  case when reliable then rank()   over (partition by reliable order by cpa_credited)   end as cpa_rank_credited
from metrics m;

alter table workspace.next_dollar.campaign_economics_gold alter column campaign comment 'Readable label. C001 is the largest spender.';
alter table workspace.next_dollar.campaign_economics_gold alter column credit_share comment 'Share of post-click conversions the advertiser credited to Criteo. Low = the vendor report overstates this campaign.';
alter table workspace.next_dollar.campaign_economics_gold alter column cpa_quartile_credited comment '1 = cheapest quarter of reliable campaigns on credited CPA, 4 = most expensive.';

create or replace view workspace.next_dollar.attribution_swing_gold
comment 'Reliable campaigns whose CPA quartile changes between the post-click and credited views.'
as
select campaign, campaign_id, spend_usd, post_click_conversions, credited_conversions, credit_share,
       cpa_post_click, cpa_credited,
       cpa_quartile_post_click, cpa_quartile_credited,
       cpa_quartile_credited - cpa_quartile_post_click as quartile_shift,
       case when cpa_quartile_credited > cpa_quartile_post_click then 'Looks better in vendor report'
            when cpa_quartile_credited < cpa_quartile_post_click then 'Looks worse in vendor report'
            else 'Same in both' end as verdict
from workspace.next_dollar.campaign_economics_gold
where reliable;

create or replace table workspace.next_dollar.daily_trend_gold
comment 'Spend by impression day; conversions by conversion day. spend_usd is indexed (30-day total = $1M).'
as
with k as (select 1000000 / sum(cost) as k from workspace.next_dollar.impressions_silver),
s as (select day, sum(cost) * any_value(k.k) as spend_usd, count_if(clicked) as clicks
      from workspace.next_dollar.impressions_silver cross join k group by day),
c as (select conversion_day as day, sum(post_click_credit) as post_click_conversions, sum(credited_credit) as credited_conversions
      from workspace.next_dollar.conversion_credit_silver group by all)
select s.day, round(s.spend_usd, 2) as spend_usd, s.clicks,
       coalesce(c.post_click_conversions, 0) as post_click_conversions,
       coalesce(c.credited_conversions, 0)   as credited_conversions
from s left join c using (day)
order by day;
