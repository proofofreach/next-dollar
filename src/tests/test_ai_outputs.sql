-- AI helper output tests, run on every dataset by the verify job after the AI stage. Each test first reads the newest
-- ai_run_log row of its stage; if the stage was skipped, the test reports the skip and does not fail.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- AO1. The newest setup run: four drafts, one per target, with model and time; never applied by code; no semicolon.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('AO1 skipped: ', coalesce(l.reason, 'no setup agent run logged'))
            when x.n <> 4 or x.n_targets <> 4 or x.n_bad > 0 or x.n_applied > 0 or x.n_semicolon > 0
            then raise_error(concat('AO1 newest setup run: ', x.n, ' drafts, ', x.n_targets, ' targets, ', x.n_bad, ' without model or time, ',
                                    x.n_applied, ' marked applied, ', x.n_semicolon, ' with a semicolon'))
            else concat('AO1 pass: 4 drafts (', x.statuses, '), model ', x.model, ', none applied, no semicolon') end as ao1_drafts
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'setup/10_draft_views.sql') l
cross join (
  select count(*) n, count(distinct target_object) n_targets, count_if(model is null or generated_at is null) n_bad,
         count_if(applied_by is not null or applied_at is not null) n_applied, count_if(sql_text like '%;%') n_semicolon,
         max(model) model, concat_ws(', ', collect_list(concat(target_object, ' ', validation_status))) statuses
  from setup_drafts
  where run_id = (select max_by(run_id, generated_at) from setup_drafts)
) x;

-- AO2. Demo only: at least 2 of the 3 input drafts parse (plan-only validation). The third is reported.
select case when {{dataset}} <> 'demo' then 'AO2 skipped: demo only'
            when coalesce(l.status, 'skipped') <> 'ok' then concat('AO2 skipped: ', coalesce(l.reason, 'no setup agent run logged'))
            when x.n_parses < 2 then raise_error(concat('AO2 only ', x.n_parses, ' of 3 input drafts parse: ', x.statuses))
            else concat('AO2 pass: ', x.n_parses, ' of 3 input drafts parse (', x.statuses, ')') end as ao2_parses
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'setup/10_draft_views.sql') l
cross join (
  select count_if(validation_status = 'parses') n_parses,
         concat_ws('; ', collect_list(concat(target_object, ' ', validation_status, coalesce(concat(' (', left(validation_detail, 120), ')'), '')))) statuses
  from setup_drafts
  where run_id = (select max_by(run_id, generated_at) from setup_drafts) and target_object like 'input_%'
) x;

-- AO3. Channel tags: one row per spend campaign, with model and time.
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('AO3 skipped: ', coalesce(l.reason, 'no channel tagging run logged'))
            when x.n <> s.n or x.n_distinct <> s.n or x.n_bad > 0
            then raise_error(concat('AO3 channel_tags has ', x.n, ' rows (', x.n_distinct, ' campaigns) for ', s.n, ' spend campaigns; ', x.n_bad, ' without model or time'))
            else concat('AO3 pass: ', x.n, ' campaigns tagged, model ', x.model, '; ', x.n_err, ' rows with an error message') end as ao3_tags
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'tagging/10_channel_tags.sql') l
cross join (select count(*) n, count(distinct campaign_id) n_distinct, count_if(model is null or tagged_at is null) n_bad,
                   count_if(error_message is not null) n_err, max(model) model
            from channel_tags) x
cross join (select count(distinct campaign_id) n from input_spend where campaign_id is not null) s;

-- AO4. Demo only: tag accuracy against the planted channel is at least 0.90.
select case when {{dataset}} <> 'demo' then 'AO4 skipped: demo only'
            when coalesce(l.status, 'skipped') <> 'ok' then concat('AO4 skipped: ', coalesce(l.reason, 'no channel tagging run logged'))
            when x.acc < 0.90 then raise_error(concat('AO4 tag accuracy ', round(x.acc, 3), ' (', x.n_ok, ' of ', x.n, '); misses: ', x.misses))
            else concat('AO4 pass: tag accuracy ', round(x.acc, 3), ' (', x.n_ok, ' of ', x.n, ')',
                        case when x.n_ok < x.n then concat('; misses: ', x.misses) else '' end) end as ao4_accuracy
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'tagging/10_channel_tags.sql') l
cross join (select count(*) n, count_if(proposed_channel = current_channel) n_ok, count_if(proposed_channel = current_channel) / count(*) acc,
                   concat_ws('; ', slice(collect_list(concat(campaign_name, ' -> ', coalesce(proposed_channel, 'NULL'))) filter (where proposed_channel is distinct from current_channel), 1, 8)) misses
            from channel_tags) x;

-- AO5. Report only: setup notes that use the word real or true (the model writes this text).
select case when coalesce(l.status, 'skipped') <> 'ok' then concat('AO5 skipped: ', coalesce(l.reason, 'no setup agent run logged'))
            else concat('AO5 report: ', x.n, ' of ', x.n_all, ' setup notes use the word real or true', case when x.n > 0 then concat(': ', x.example) else '' end) end as ao5_wording
from (select max_by(status, run_at) status, max_by(reason, run_at) reason from ai_run_log where stage = 'setup/10_draft_views.sql') l
cross join (select count_if(notes rlike '(?i)\\b(real|true)\\b') n, count(*) n_all,
                   left(max(notes) filter (where notes rlike '(?i)\\b(real|true)\\b'), 200) example
            from setup_drafts) x;
