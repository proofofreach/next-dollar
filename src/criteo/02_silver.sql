-- Silver: typed, cleaned impressions, plus one row per (conversion, campaign) with the credit each view gives.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table impressions_silver
comment 'One row per impression. Sentinel -1 values become NULL. day = whole days since the first impression.'
as
select
  cast(floor(timestamp / 86400) as int)                    as day,
  timestamp                                                as ts_seconds,
  uid                                                      as user_id,
  campaign                                                 as campaign_id,
  click = 1                                                as clicked,
  cost,
  conversion = 1                                           as led_to_conversion,
  nullif(conversion_id, -1)                                as conversion_id,
  nullif(conversion_timestamp, -1)                         as conversion_ts_seconds,
  attribution = 1                                          as credited_to_criteo,
  case when conversion = 1 then click_pos end              as click_pos,
  case when conversion = 1 then click_nb end               as click_nb,
  nullif(time_since_last_click, -1)                        as seconds_since_last_click
from impressions_bronze;

-- Credit rules:
--   post_click_credit: every conversion that followed a click, split equally across the clicks in its path.
--   credited_credit:   only conversions the advertiser credited to Criteo, split equally across the credited clicks.
-- 99.3% of conversions touch one campaign, so the split only matters for the other 0.7%.
create or replace table conversion_credit_silver
comment 'One row per (conversion_id, campaign_id) with fractional credit under the post-click and credited views.'
as
with touches as (
  select conversion_id, campaign_id,
         count(*)                                    as clicks_in_path,
         count_if(credited_to_criteo)                as credited_clicks,
         min(conversion_ts_seconds)                  as conversion_ts_seconds
  from impressions_silver
  where conversion_id is not null and clicked
  group by all
),
totals as (
  select conversion_id,
         sum(clicks_in_path)  as path_clicks,
         sum(credited_clicks) as path_credited_clicks
  from touches group by all
)
select
  t.conversion_id,
  t.campaign_id,
  cast(floor(t.conversion_ts_seconds / 86400) as int)                       as conversion_day,
  t.clicks_in_path,
  t.credited_clicks,
  t.clicks_in_path / tot.path_clicks                                        as post_click_credit,
  coalesce(t.credited_clicks / nullif(tot.path_credited_clicks, 0), 0)      as credited_credit
from touches t join totals tot using (conversion_id);
