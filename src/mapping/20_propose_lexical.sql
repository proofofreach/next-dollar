-- Mapping proposals, lexical part (no AI). Runs in the setup and verify jobs, never in the build. It scores every pair
-- of an in-scope CRM campaign and an ad-platform campaign by name and UTM similarity, keeps the best candidates, and
-- writes proposals. Proposals change no number. A person approves them into campaign_map. See docs/mapping.md.
--
-- Review
-- select crm_campaign_id, crm_text, source_campaign_id, source_text, confidence, margin
-- from campaign_map_proposals where suggested order by confidence desc;
--
-- Approve the ones you checked
-- insert into campaign_map
-- select crm_campaign_id, source_campaign_id, method, confidence, current_user(), current_timestamp(), 'approved from proposal'
-- from campaign_map_proposals
-- where rank = 1 and crm_campaign_id in ('<id>', '<id>');
--
-- Mark a CRM campaign that has no ad campaign
-- insert into campaign_map values ('<crm id>', null, 'not_paid', null, current_user(), current_timestamp(), 'event, not paid media');
--
-- Then run the build again. The gate re-checks the match rate.
--
-- In scope: CRM IDs that resolve as unmatched, map_target_missing or seed (seeded demo rows stay in scope, so the demo
-- and the tests can compare proposals with the approved map). IDs approved by a person or auto-approved are out of scope.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace function map_norm(s STRING) returns STRING
comment 'Lower case, non-alphanumerics to single spaces, trimmed. For name matching only.'
return trim(regexp_replace(lower(coalesce(s, '')), '[^a-z0-9]+', ' '));

create or replace table campaign_map_candidates
comment 'Candidate pairs for mapping proposals: per in-scope CRM campaign, the 5 ad-platform campaigns with the highest lexical score plus every pair with equal UTM campaign. Inputs to campaign_map_proposals; nothing else reads this table.'
as
with scope as (
  select crm_campaign_id from campaign_map_effective where map_method in ('unmatched', 'map_target_missing', 'seed')
),
crm as (
  select s.crm_campaign_id,
         coalesce(nullif(concat_ws(' | ', n.crm_campaign_name, n.utm_campaign, n.campaign_type), ''), s.crm_campaign_id) as crm_text,
         n.utm_campaign as crm_utm
  from scope s
  left join (select crm_campaign_id, max(crm_campaign_name) as crm_campaign_name, max(utm_campaign) as utm_campaign,
                    max(campaign_type) as campaign_type
             from input_crm_campaigns group by crm_campaign_id) n using (crm_campaign_id)
),
spend_ids as (
  select campaign_id, max(channel) as channel, sum(spend) > 0 as has_spend
  from input_spend where campaign_id is not null group by campaign_id
),
src as (
  select coalesce(n.campaign_id, s.campaign_id) as source_campaign_id,
         concat_ws(' | ', coalesce(n.campaign_name, n.campaign_id, s.campaign_id), n.utm_campaign, coalesce(n.channel, s.channel)) as source_text,
         n.utm_campaign as source_utm, coalesce(s.has_spend, false) as source_has_spend
  from (select campaign_id, max(campaign_name) as campaign_name, max(channel) as channel, max(utm_campaign) as utm_campaign
        from input_source_campaigns where campaign_id is not null group by campaign_id) n
  full outer join spend_ids s on s.campaign_id = n.campaign_id
),
guard as (select (select count(*) from crm) * (select count(*) from src) as n_pairs),
pairs as (
  select c.crm_campaign_id, s.source_campaign_id, c.crm_text, s.source_text, s.source_has_spend,
         coalesce(map_norm(c.crm_utm) <> '' and map_norm(s.source_utm) <> '' and map_norm(c.crm_utm) = map_norm(s.source_utm), false) as utm_equal,
         array_distinct(split(map_norm(c.crm_text), ' ')) as ta, array_distinct(split(map_norm(s.source_text), ' ')) as tb,
         map_norm(c.crm_text) as na, map_norm(s.source_text) as nb
  from crm c
  cross join src s
  cross join guard g
  where case when g.n_pairs > 5000000
             then raise_error(concat('too many pairs for lexical matching (', g.n_pairs, '); set enable_vector_search=true or narrow the inputs'))
             else true end
),
scored as (
  select p.*,
         size(array_intersect(ta, tb)) / greatest(size(array_union(ta, tb)), 1) as tok_jaccard,
         1 - levenshtein(na, nb) / greatest(length(na), length(nb), 1) as lev_sim
  from pairs p
),
final as (
  select s.*, case when utm_equal then 1.0D else round(0.6 * tok_jaccard + 0.4 * lev_sim, 3) end as lexical_score
  from scored s
),
ranked as (
  select f.*, row_number() over (partition by crm_campaign_id order by lexical_score desc, source_campaign_id) as rn from final f
)
select crm_campaign_id, source_campaign_id, crm_text, source_text, source_has_spend, utm_equal,
       round(tok_jaccard, 3) as tok_jaccard, round(lev_sim, 3) as lev_sim, lexical_score, 'lexical' as candidate_source
from ranked
where rn <= 5 or utm_equal;

create or replace table campaign_map_proposals
comment 'Proposals only. Nothing here changes any number until a person copies a row into campaign_map.'
as
with r as (
  select c.*, c.lexical_score as confidence,
         row_number() over (partition by c.crm_campaign_id order by c.lexical_score desc, c.source_campaign_id) as rk
  from campaign_map_candidates c
),
m as (
  select r.*, max(case when rk = 2 then confidence end) over (partition by crm_campaign_id) as second
  from r
)
select m.crm_campaign_id, m.source_campaign_id, m.crm_text, m.source_text, m.source_has_spend,
       m.lexical_score, cast(null as double) as ai_score, m.confidence, cast(m.rk as int) as rank,
       case when m.rk = 1 then round(m.confidence - coalesce(m.second, 0), 3) end as margin,
       m.rk = 1 and m.confidence >= cast({{map_review_threshold}} as double) as suggested,
       'lexical' as method, 'none' as model, current_timestamp() as proposed_at,
       e.map_method as current_map_method, e.source_campaign_id as current_source_campaign_id
from m
join campaign_map_effective e using (crm_campaign_id);

select concat('lexical proposals: ', count(distinct crm_campaign_id), ' CRM campaigns in scope, ', count(*), ' candidate pairs, ',
              count_if(suggested), ' suggested at confidence >= ', {{map_review_threshold}}) as proposals_summary
from campaign_map_proposals;
