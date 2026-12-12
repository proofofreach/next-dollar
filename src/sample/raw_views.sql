-- Demo only: views and a table that only the setup agent and the verify tests read, so the install does not build them. The runner
-- runs this file at the start of the ai_all and verify_ai stages when dataset = demo.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table sample_mapping_truth
comment 'Synthetic data only: the planted link between CRM and ad-platform campaign IDs. Used by tests, never by the analysis.'
as
select crm_campaign_id, campaign_id as source_campaign_id, variant, case when mismatched then 'mismatched' else 'exact' end as kind
from sample_campaign_names
union all
select crm_campaign_id, cast(null as string), cast(null as int), 'crm_only'
from input_crm_campaigns
where campaign_type <> 'Paid';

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
