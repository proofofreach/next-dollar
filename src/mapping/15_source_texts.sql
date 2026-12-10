-- Source texts for the optional Vector Search candidates (docs/mapping.md). Not part of any job: only
-- scripts/setup_vector_search.sh runs this file. No AI call here; the Delta Sync index that the script creates on this
-- table computes the embeddings with embedding_endpoint, in its own sync pipeline.
-- The source universe is the same as in 20_propose_lexical.sql: input_source_campaigns full-outer-joined to the
-- campaign IDs of input_spend. Change data feed is on, as a Delta Sync index needs it.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table map_source_texts
tblproperties (delta.enableChangeDataFeed = true)
comment 'Ad-platform campaign texts for the optional Vector Search index map_source_index. Rebuilt by scripts/setup_vector_search.sh. Nothing in the build reads it.'
as
with spend_ids as (
  select campaign_id, max(channel) as channel, sum(spend) > 0 as has_spend
  from input_spend where campaign_id is not null group by campaign_id
)
select coalesce(n.campaign_id, s.campaign_id) as source_campaign_id,
       concat_ws(' | ', coalesce(n.campaign_name, n.campaign_id, s.campaign_id), n.utm_campaign, coalesce(n.channel, s.channel)) as source_text,
       n.utm_campaign as source_utm, coalesce(s.has_spend, false) as source_has_spend
from (select campaign_id, max(campaign_name) as campaign_name, max(channel) as channel, max(utm_campaign) as utm_campaign
      from input_source_campaigns where campaign_id is not null group by campaign_id) n
full outer join spend_ids s on s.campaign_id = n.campaign_id;

alter table map_source_texts alter column source_campaign_id comment 'Ad-platform campaign ID. Primary key of the index.';
alter table map_source_texts alter column source_text comment 'Campaign name, UTM campaign and channel, joined with |. The index embeds this column.';

select concat('map_source_texts: ', count(*), ' ad-platform campaigns') as summary from map_source_texts;
