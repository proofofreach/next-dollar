-- Mapping proposal tests, demo only, run by the verify job after the AI stage. They compare proposals with the planted
-- links in sample_mapping_truth. Each test (except MA2) first reads the newest ai_run_log row for the AI stage; if the
-- stage was skipped, the test reports the skip and does not fail.
-- MA1 and MA3 are report-only (AI mapping is experimental; see docs/mapping.md). MA4 and MA5 fail the job.
-- Correct: the rank-1 source_campaign_id equals the planted one. Precision = correct suggested / all suggested (a
-- suggestion for a CRM-only campaign is wrong). Recall = mismatched campaigns with a correct suggestion / 16.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- MA1. AI proposals at map_review_threshold: target precision >= 0.90 and recall >= 0.80.
-- Report only: on 2026-12-09 no threshold in {0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80} met the target (the PRD's
-- calibration rule), so AI mapping is labeled experimental and this test reports instead of failing. docs/mapping.md.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('MA1 skipped: ', coalesce(l.reason, 'no AI mapping run logged'))
            when coalesce(x.precision_, 0) < 0.90 or x.recall < 0.80
            then concat('MA1 below target: at threshold ', {{map_review_threshold}}, ' precision ', coalesce(cast(round(x.precision_, 3) as string), 'n/a'),
                        ' (', x.n_correct, ' of ', x.n_sugg, '), recall ', round(x.recall, 3), ' (', x.n_found, ' of 16); target precision 0.90, recall 0.80')
            else concat('MA1 pass at threshold ', {{map_review_threshold}}, ': precision ', round(x.precision_, 3), ' (', x.n_correct, ' of ', x.n_sugg,
                        '), recall ', round(x.recall, 3), ' (', x.n_found, ' of 16)') end as ma1_ai
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'mapping/21_propose_ai.sql') l
cross join (
  select count(*) n_sugg, count_if(p.source_campaign_id = t.source_campaign_id) n_correct,
         count_if(p.source_campaign_id = t.source_campaign_id) / nullif(count(*), 0) precision_,
         count_if(p.source_campaign_id = t.source_campaign_id and t.kind = 'mismatched') n_found,
         count_if(p.source_campaign_id = t.source_campaign_id and t.kind = 'mismatched') / 16 recall
  from campaign_map_proposals p join sample_mapping_truth t using (crm_campaign_id)
  where p.suggested
) x;

-- MA2. Lexical baseline (report only): the same rule with confidence = lexical_score.
select concat('MA2 lexical baseline at threshold ', {{map_review_threshold}}, ': precision ', coalesce(cast(round(n_correct / nullif(n_sugg, 0), 3) as string), 'n/a'),
              ' (', n_correct, ' of ', n_sugg, '), recall ', round(n_found / 16, 3), ' (', n_found, ' of 16)') as ma2_lexical
from (
  select count(*) n_sugg, count_if(r.source_campaign_id = t.source_campaign_id) n_correct,
         count_if(r.source_campaign_id = t.source_campaign_id and t.kind = 'mismatched') n_found
  from (select *, row_number() over (partition by crm_campaign_id order by lexical_score desc, source_campaign_id) as lk
        from campaign_map_proposals) r
  join sample_mapping_truth t using (crm_campaign_id)
  where r.lk = 1 and r.lexical_score >= cast({{map_review_threshold}} as double)
);

-- MA3. Strict cut (what auto-approve at 0.90 would take): rank 1, confidence >= 0.90, margin >= 0.10. Target precision 1.
-- Report only, for the same reason as MA1.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('MA3 skipped: ', coalesce(l.reason, 'no AI mapping run logged'))
            when x.n_sugg > x.n_correct
            then concat('MA3 below target: strict cut has ', x.n_sugg - x.n_correct, ' wrong links of ', x.n_sugg, '; recall ', round(x.n_found / 16, 3))
            else concat('MA3 pass: strict cut has ', x.n_sugg, ' links, all correct (precision ', case when x.n_sugg > 0 then '1.00' else 'n/a' end,
                        '); recall ', round(x.n_found / 16, 3), ' (', x.n_found, ' of 16)') end as ma3_strict
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'mapping/21_propose_ai.sql') l
cross join (
  select count(*) n_sugg, count_if(p.source_campaign_id = t.source_campaign_id) n_correct,
         count_if(p.source_campaign_id = t.source_campaign_id and t.kind = 'mismatched') n_found
  from campaign_map_proposals p join sample_mapping_truth t using (crm_campaign_id)
  where p.rank = 1 and p.confidence >= 0.90 and p.margin >= 0.10
) x;

-- MA4. No CRM-only campaign gets a suggestion.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('MA4 skipped: ', coalesce(l.reason, 'no AI mapping run logged'))
            when x.n > 0 then raise_error(concat('MA4 ', x.n, ' CRM-only campaigns have a suggested proposal: ', x.ids))
            else 'MA4 pass: none of the 4 CRM-only campaigns has a suggested proposal' end as ma4_crm_only
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'mapping/21_propose_ai.sql') l
cross join (
  select count(*) n, concat_ws(', ', collect_list(concat(p.crm_campaign_id, ' -> ', p.source_campaign_id, ' (', p.confidence, ')'))) ids
  from campaign_map_proposals p join sample_mapping_truth t using (crm_campaign_id)
  where p.suggested and t.kind = 'crm_only'
) x;

-- MA5. Audit columns on every proposal row.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('MA5 skipped: ', coalesce(l.reason, 'no AI mapping run logged'))
            when x.n_bad > 0 then raise_error(concat('MA5 ', x.n_bad, ' proposal rows without model, method or proposed_at'))
            else concat('MA5 pass: ', x.n, ' proposal rows, all with model (', x.models, '), method and proposed_at') end as ma5_audit
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'mapping/21_propose_ai.sql') l
cross join (
  select count(*) n, count_if(model is null or method is null or proposed_at is null) n_bad,
         concat_ws(', ', collect_set(model)) models
  from campaign_map_proposals
) x;
