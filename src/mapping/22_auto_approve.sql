-- Optional auto-approval of mapping proposals (no AI call). Runs in the setup and verify jobs after the proposals.
-- With map_auto_approve_threshold empty (the default) it changes nothing. With a number between 0.5 and 1 it inserts
-- into campaign_map each proposal with rank 1, confidence at or above the threshold, margin at least 0.10, a source
-- campaign with spend, a CRM ID that is unmatched or whose map target is missing, and no stronger rank-1 proposal for
-- the same source campaign. Rows are marked approved_by = 'auto:threshold=<x>'. It never updates or deletes a row.
-- Trade-off: with the threshold set, a model score decides which booked outcomes count, so plan numbers can change
-- without a person's review. The readiness gate reports the count (auto_approved_mappings, a warning).
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when {{map_auto_approve_threshold}} = '' then 'auto-approve off: map_auto_approve_threshold is empty'
            when try_cast({{map_auto_approve_threshold}} as double) is null
              or try_cast({{map_auto_approve_threshold}} as double) not between 0.5 and 1
            then raise_error('map_auto_approve_threshold must be empty or a number between 0.5 and 1')
            else concat('auto-approve on: threshold ', {{map_auto_approve_threshold}}) end as auto_approve;

insert into campaign_map
select p.crm_campaign_id, p.source_campaign_id, concat('auto_', p.method), p.confidence,
       concat('auto:threshold=', {{map_auto_approve_threshold}}), current_timestamp(),
       'Approved by map_auto_approve_threshold, not by a person.'
from campaign_map_proposals p
where {{map_auto_approve_threshold}} <> ''
  and p.rank = 1
  and p.confidence >= try_cast({{map_auto_approve_threshold}} as double)
  and p.margin >= 0.10
  and p.source_has_spend
  and p.current_map_method in ('unmatched', 'map_target_missing')
  and not exists (select 1 from campaign_map_proposals q
                  where q.rank = 1 and q.source_campaign_id = p.source_campaign_id and q.confidence > p.confidence);
