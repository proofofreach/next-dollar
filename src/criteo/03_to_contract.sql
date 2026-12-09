-- Criteo case study: map the Criteo silver tables to the input contract.
-- Criteo publishes cost in transformed units and no calendar dates, so:
--   spend is indexed (the 30-day total across all 675 campaigns = $1,000,000), and
--   date = 2017-01-01 + day index (a placeholder calendar, not real dates).
-- Platform conversions = every conversion after a click (closest to a vendor report).
-- Booked conversions  = conversions the advertiser credited to Criteo.
-- Campaign ids become readable labels: C001 is the largest spender.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table criteo_campaign_labels comment 'Criteo campaign id to readable label (C001 = largest spender).' as
select campaign_id as criteo_campaign_id,
       concat('C', lpad(cast(row_number() over (order by sum(cost) desc, campaign_id) as string), 3, '0')) as campaign_id
from impressions_silver
group by campaign_id;

create or replace table input_spend
comment 'Input contract, Criteo case study. spend is indexed (30-day total = $1M); date is a placeholder calendar starting 2017-01-01.'
as
with k as (select 1000000 / sum(cost) as k from impressions_silver)
select l.campaign_id, 'Display' as channel, date_add(date'2017-01-01', s.day) as date,
       round(sum(s.cost) * any_value(k.k), 4) as spend
from impressions_silver s
join criteo_campaign_labels l on l.criteo_campaign_id = s.campaign_id
cross join k
group by all;

create or replace table input_platform_conversions
comment 'Input contract, Criteo case study: every conversion after a click, split equally across clicks in the path, by conversion day.'
as
select l.campaign_id, date_add(date'2017-01-01', c.conversion_day) as date,
       sum(c.post_click_credit) as conversions, cast(null as double) as value
from conversion_credit_silver c
join criteo_campaign_labels l on l.criteo_campaign_id = c.campaign_id
group by all;

create or replace table input_booked_conversions
comment 'Input contract, Criteo case study: conversions the advertiser credited to Criteo, by conversion day.'
as
select l.campaign_id, date_add(date'2017-01-01', c.conversion_day) as date,
       sum(c.credited_credit) as conversions, cast(null as double) as value
from conversion_credit_silver c
join criteo_campaign_labels l on l.criteo_campaign_id = c.campaign_id
where c.credited_credit > 0
group by all;
