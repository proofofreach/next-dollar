-- Channel tags (prefix ai: in the runner). Runs in the setup and verify jobs only, when enable_ai is true and a probe
-- call to ai_classify succeeds. It proposes a marketing channel per spend campaign from the campaign name, for teams
-- whose channel field is free text. Nothing reads channel_tags; use it when you write your input_spend view.
-- Sent to the model: campaign names only. See docs/ai-features.md.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table channel_tags
comment 'Proposed channel per campaign from its name. A helper for free-text names. Nothing reads this table; use it when you write your input_spend view.'
as
with c as (
  select s.campaign_id, coalesce(n.campaign_name, s.campaign_id) as campaign_name, s.channel as current_channel
  from (select campaign_id, max(channel) as channel from input_spend where campaign_id is not null group by all) s
  left join (select campaign_id, max(campaign_name) as campaign_name from input_source_campaigns group by all) n using (campaign_id)
),
r as (
  select c.*, ai_classify(c.campaign_name, {{channel_list}},
           map('version', '2.1', 'enableConfidenceScores', 'true',
               'instructions', 'Each text is the name of a paid marketing campaign. Choose the marketing channel it ran in.')) as result
  from c
)
select campaign_id, campaign_name, current_channel,
       cast(result:response[0].value as string)            as proposed_channel,
       cast(result:response[0].confidence_score as double) as confidence,
       cast(result:error_message as string)                as error_message,
       'ai_classify v2.1' as model, current_timestamp() as tagged_at
from r;

select concat('channel tags: ', count(*), ' campaigns tagged, ', count_if(proposed_channel = current_channel), ' agree with input_spend.channel, ',
              count_if(error_message is not null), ' errors') as tags_summary
from channel_tags;
