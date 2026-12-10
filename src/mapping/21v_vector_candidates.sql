-- Optional Vector Search candidates (prefix ai: in the runner). Runs in the setup and verify jobs before
-- 21_propose_ai.sql, only when enable_vector_search is true, enable_ai is true and the index map_source_index answers
-- a probe query. scripts/setup_vector_search.sh creates the index. See docs/mapping.md.
-- For each in-scope CRM campaign it adds the 5 nearest ad-platform campaigns by embedding to campaign_map_candidates,
-- with candidate_source = 'vector_search', and scores them with the same lexical features as 20_propose_lexical.sql.
-- Pairs that are already lexical candidates are not added again. Proposals change no number.
-- Sent to the embedding model: the CRM campaign text (name, UTM campaign, campaign type).
-- {{vs_index}} is derived by the runner from catalog and schema: vector_search() needs a constant index name.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

insert into campaign_map_candidates
with crm as (
  select crm_campaign_id, max(crm_text) as crm_text from campaign_map_candidates group by crm_campaign_id
),
vs as (
  select c.crm_campaign_id, c.crm_text, v.source_campaign_id
  from crm c,
  lateral (select source_campaign_id from vector_search(index => {{vs_index}}, query_text => c.crm_text, num_results => 5)) v
),
pairs as (
  select vs.crm_campaign_id, vs.source_campaign_id, vs.crm_text, t.source_text, t.source_has_spend,
         array_distinct(split(map_norm(vs.crm_text), ' ')) as ta, array_distinct(split(map_norm(t.source_text), ' ')) as tb,
         map_norm(vs.crm_text) as na, map_norm(t.source_text) as nb
  from vs
  join map_source_texts t using (source_campaign_id)
  left anti join campaign_map_candidates k using (crm_campaign_id, source_campaign_id)
),
scored as (
  select p.*,
         size(array_intersect(ta, tb)) / greatest(size(array_union(ta, tb)), 1) as tok_jaccard,
         1 - levenshtein(na, nb) / greatest(length(na), length(nb), 1) as lev_sim
  from pairs p
)
-- Equal UTMs are already lexical candidates, so a pair added here never has utm_equal.
select crm_campaign_id, source_campaign_id, crm_text, source_text, source_has_spend, false as utm_equal,
       round(tok_jaccard, 3) as tok_jaccard, round(lev_sim, 3) as lev_sim,
       round(0.6 * tok_jaccard + 0.4 * lev_sim, 3) as lexical_score, 'vector_search' as candidate_source
from scored;

select concat('vector candidates: ', count_if(candidate_source = 'vector_search'), ' pairs added; ', count(*), ' candidate pairs in all') as summary
from campaign_map_candidates;
