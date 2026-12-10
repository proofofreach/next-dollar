-- Campaign map, deterministic part. Runs as the mapping task of every build, before the readiness gate. No AI.
-- Booked outcomes carry the CRM's campaign ID. This file resolves each CRM ID to an ad-platform (spend) campaign ID:
-- an approved campaign_map row wins; else an ID that also exists in input_spend maps to itself (exact); else it is
-- unmatched and goes to the review queue. gold reads booked outcomes only through input_booked_mapped. See docs/mapping.md.
-- campaign_map, readiness_reference and ai_run_log hold people's decisions or an audit trail: create table if not
-- exists only. Nothing in this project replaces, drops or truncates them.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- Keep this DDL identical to the one in src/sample/generate_synthetic.sql.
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

-- Optional inputs. Created empty if absent; a table or view you made with the same name is kept.
create table if not exists input_source_campaigns (
  campaign_id STRING, campaign_name STRING, channel STRING, status STRING, utm_campaign STRING
)
comment 'Optional input: the ad-platform campaign list (ID, name, channel, status, UTM campaign). Used by mapping proposals and channel tags only.';

create table if not exists input_crm_campaigns (
  crm_campaign_id STRING, crm_campaign_name STRING, campaign_type STRING, utm_campaign STRING
)
comment 'Optional input: the CRM campaign list (ID, name, type, UTM campaign). Used by mapping proposals and the review queue only.';

create table if not exists readiness_reference (
  metric STRING COMMENT 'booked_conversions or booked_value.',
  period_start DATE, period_end DATE,
  value DOUBLE COMMENT 'The number from a CRM report the team trusts.',
  source STRING COMMENT 'Which report.'
)
comment 'Optional input: numbers from a CRM report the team trusts. The readiness gate compares input_booked_conversions with each row (check crm_tieout).';

create table if not exists ai_run_log (
  run_at TIMESTAMP COMMENT 'When the stage ran or was skipped.',
  stage STRING COMMENT 'SQL file of the AI stage, without the ai: prefix.',
  status STRING COMMENT 'ok or skipped.',
  reason STRING COMMENT 'Why the stage was skipped; NULL when it ran.',
  model STRING COMMENT 'ai_similarity, ai_classify v2.1, or the llm_endpoint value.',
  rows_written BIGINT COMMENT 'Rows in the stage output table; NULL when skipped.'
)
comment 'One row per AI stage run or skip. Audit trail; nothing reads it to change a number.';

create or replace view campaign_map_effective
comment 'How each CRM campaign ID resolves today: an approved campaign_map row wins; else an ID that also exists in input_spend maps to itself (method exact); else it is unmatched.'
as
with src as (select distinct campaign_id from input_spend),
crm as (select distinct campaign_id as crm_campaign_id from input_booked_conversions where campaign_id is not null),
m as (select * from campaign_map qualify row_number() over (partition by crm_campaign_id order by approved_at desc) = 1)
select c.crm_campaign_id,
       case when m.crm_campaign_id is not null and m.source_campaign_id is null then null
            when m.crm_campaign_id is not null and ms.campaign_id is not null then m.source_campaign_id
            when m.crm_campaign_id is not null then null
            when s.campaign_id is not null then c.crm_campaign_id end as source_campaign_id,
       case when m.crm_campaign_id is not null and m.source_campaign_id is null then 'not_paid'
            when m.crm_campaign_id is not null and ms.campaign_id is not null then m.method
            when m.crm_campaign_id is not null then 'map_target_missing'
            when s.campaign_id is not null then 'exact' else 'unmatched' end as map_method,
       m.confidence, m.approved_by, m.approved_at
from crm c
left join m using (crm_campaign_id)
left join src ms on ms.campaign_id = m.source_campaign_id
left join src s on s.campaign_id = c.crm_campaign_id;

create or replace view input_booked_mapped
comment 'input_booked_conversions with each CRM campaign ID resolved through campaign_map_effective. campaign_id is the ad-platform ID, NULL when the row is not mapped. The model reads booked outcomes only from here.'
as
select e.source_campaign_id as campaign_id, b.campaign_id as crm_campaign_id, b.date, b.conversions, b.value, e.map_method
from input_booked_conversions b
left join campaign_map_effective e on e.crm_campaign_id = b.campaign_id;

create or replace table unmatched_campaigns
comment 'Review queue. booked_no_spend rows are booked outcomes that no plan can see until someone maps them in campaign_map or marks them not_paid. spend_no_booked rows are spend campaigns with no mapped booked outcome on any day.'
as
with bk as (
  select m.crm_campaign_id as campaign_id, sum(m.conversions) as booked_conversions, sum(m.value) as booked_value,
         min(m.date) as first_date, max(m.date) as last_date
  from input_booked_mapped m
  where m.map_method in ('unmatched', 'map_target_missing')
  group by m.crm_campaign_id
),
booked_mapped as (
  select campaign_id
  from input_booked_mapped
  where campaign_id is not null
  group by campaign_id
  having coalesce(sum(conversions), 0) <> 0 or coalesce(sum(value), 0) <> 0
),
sp as (
  select campaign_id, max(channel) as channel, sum(spend) as spend, min(date) as first_date, max(date) as last_date
  from input_spend
  where campaign_id is not null
  group by campaign_id
  having sum(spend) > 0
),
tot as (
  select (select coalesce(sum(value), 0) from input_booked_conversions) as all_value,
         (select coalesce(sum(conversions), 0) from input_booked_conversions) as all_conversions,
         (select coalesce(sum(spend), 0) from input_spend) as all_spend
),
q as (
  select 'booked_no_spend' as side, bk.campaign_id, n.crm_campaign_name as campaign_name, cast(null as string) as channel,
         coalesce(bk.booked_conversions, 0) as booked_conversions, cast(coalesce(bk.booked_value, 0) as double) as booked_value,
         cast(0 as double) as spend, bk.first_date, bk.last_date,
         case when tot.all_value > 0 then coalesce(bk.booked_value, 0) / tot.all_value
              else coalesce(bk.booked_conversions, 0) / nullif(tot.all_conversions, 0) end as share_of_side
  from bk
  cross join tot
  left join (select crm_campaign_id, max(crm_campaign_name) as crm_campaign_name from input_crm_campaigns group by all) n
    on n.crm_campaign_id = bk.campaign_id
  union all
  select 'spend_no_booked', sp.campaign_id, n.campaign_name, sp.channel,
         cast(0 as double), cast(0 as double), cast(sp.spend as double), sp.first_date, sp.last_date,
         sp.spend / nullif(tot.all_spend, 0)
  from sp
  cross join tot
  left join (select campaign_id, max(campaign_name) as campaign_name from input_source_campaigns group by all) n using (campaign_id)
  where sp.campaign_id not in (select campaign_id from booked_mapped)
)
select q.*, cast(row_number() over (partition by side order by share_of_side desc, campaign_id) as int) as size_rank
from q;

create or replace table readiness_tieout
comment 'One row per readiness_reference row: the reference number, the same sum over all rows of input_booked_conversions in its period, and the relative gap. The readiness gate checks the largest gap (crm_tieout).'
as
with r as (select row_number() over (order by metric, period_start, period_end, source, value) as rid, * from readiness_reference)
select r.metric, r.period_start, r.period_end, r.value as reference_value, r.source,
       sum(case when r.metric = 'booked_value' then b.value else b.conversions end) as our_value,
       abs(sum(case when r.metric = 'booked_value' then b.value else b.conversions end) / nullif(r.value, 0) - 1) as rel_diff
from r
left join input_booked_conversions b on b.date between r.period_start and r.period_end
group by r.rid, r.metric, r.period_start, r.period_end, r.value, r.source;

-- One row for the job log.
select concat('campaign map: ', (select count(*) from campaign_map_effective), ' CRM campaign IDs (',
              (select concat_ws(', ', collect_list(concat(map_method, ' ', n))) from (select map_method, count(*) n from campaign_map_effective group by all order by map_method)),
              '); queue: ', (select count_if(side = 'booked_no_spend') from unmatched_campaigns), ' booked_no_spend, ',
              (select count_if(side = 'spend_no_booked') from unmatched_campaigns), ' spend_no_booked') as mapping_summary;
