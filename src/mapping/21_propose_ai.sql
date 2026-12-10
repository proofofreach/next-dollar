-- Mapping proposals, AI part (prefix ai: in the runner). Runs in the setup and verify jobs after 20_propose_lexical.sql,
-- only when enable_ai is true and a probe call to ai_similarity succeeds. It replaces campaign_map_proposals with the
-- same columns, scored by the mean of ai_similarity and the lexical score.
-- Why the mean: ai_similarity's score is relative and fit for ranking only; it is not a probability. The lexical score
-- is an independent, deterministic signal. A pair that both rank high is safer than one only the model likes.
-- The thresholds were calibrated on synthetic campaign names (docs/mapping.md). Proposals change no number.
-- Sent to the model: the two campaign texts of each candidate pair (names, UTM campaign, channel, CRM campaign type).
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table campaign_map_proposals
comment 'Proposals only. Nothing here changes any number until a person copies a row into campaign_map.'
as
with cand as (
  select c.*, count(*) over () as n_cand
  from campaign_map_candidates c
),
-- ai_similarity is called once per candidate pair, here.
s as (
  select cand.*,
         case when n_cand > 20000 then raise_error(concat('too many candidate pairs for AI scoring (', n_cand, ')'))
              else ai_similarity(crm_text, source_text) end as ai_score
  from cand
),
r as (
  select s.*, case when utm_equal then 1.0D else round((ai_score + lexical_score) / 2, 3) end as confidence
  from s
),
k as (
  select r.*, row_number() over (partition by crm_campaign_id order by confidence desc, source_campaign_id) as rk
  from r
),
m as (
  select k.*, max(case when rk = 2 then confidence end) over (partition by crm_campaign_id) as second
  from k
)
select m.crm_campaign_id, m.source_campaign_id, m.crm_text, m.source_text, m.source_has_spend,
       m.lexical_score, cast(m.ai_score as double) as ai_score, m.confidence, cast(m.rk as int) as rank,
       case when m.rk = 1 then round(m.confidence - coalesce(m.second, 0), 3) end as margin,
       m.rk = 1 and m.confidence >= cast({{map_review_threshold}} as double) as suggested,
       'ai_similarity' as method, 'ai_similarity (Databricks-managed model)' as model, current_timestamp() as proposed_at,
       e.map_method as current_map_method, e.source_campaign_id as current_source_campaign_id
from m
join campaign_map_effective e using (crm_campaign_id);

select concat('AI proposals: ', count(distinct crm_campaign_id), ' CRM campaigns, ', count(*), ' pairs scored with ai_similarity, ',
              count_if(suggested), ' suggested at confidence >= ', {{map_review_threshold}}) as proposals_summary
from campaign_map_proposals;
