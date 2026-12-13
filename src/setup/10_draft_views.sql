-- Setup agent (prefix ai: in the runner). Runs in the setup and verify jobs only, when enable_ai is true,
-- setup_source_schema is set and a probe call to llm_endpoint succeeds. It reads the column metadata of the tables in
-- setup_source_schema that match setup_table_pattern and asks the model to draft one SELECT per input view and one for
-- campaign_map. The drafts are text for a person to review. Nothing here is run or applied. The runner then checks each
-- draft with EXPLAIN and DESCRIBE QUERY only (plan-only validation), and writes the result to validation_status.
-- Sent to the model: table names, column names and data types, and the contract text. No rows and no values.
-- See docs/ai-features.md.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create table if not exists setup_drafts (
  draft_id STRING COMMENT 'uuid() per draft.',
  run_id STRING COMMENT 'One uuid() per run, shared by the run''s four drafts.',
  target_object STRING COMMENT 'input_spend, input_platform_conversions, input_booked_conversions or campaign_map.',
  sql_text STRING COMMENT 'The drafted SELECT. Empty when the model found no source.',
  notes STRING COMMENT 'The model''s assumptions and open questions.',
  source_schema STRING COMMENT 'setup_source_schema of the run.',
  source_tables STRING COMMENT 'The schema digest that was sent: table names, column names and types.',
  model STRING COMMENT 'llm_endpoint of the run.',
  generated_at TIMESTAMP,
  validation_status STRING COMMENT 'not_checked, parses, parse_error, rejected_unsafe or empty. Set by plan-only validation (EXPLAIN, DESCRIBE QUERY).',
  validation_detail STRING COMMENT 'Error text, or the missing contract columns.',
  applied_by STRING COMMENT 'NULL. A person fills it when they apply a draft. No code writes it.',
  applied_at TIMESTAMP COMMENT 'NULL. A person fills it when they apply a draft. No code writes it.'
)
comment 'SQL drafted by a language model for review. Nothing here is run or applied automatically.';

-- One model call per run, stored first so the model is called once.
create or replace table setup_agent_raw
comment 'The setup agent''s raw model response for the newest run. Read setup_drafts instead.'
as
with cols as (
  select table_name, ordinal_position, concat(column_name, ' ', lower(data_type)) as col
  from identifier(split_part({{setup_source_schema}}, '.', 1) || '.information_schema.columns')
  where table_schema = split_part({{setup_source_schema}}, '.', 2) and table_name like {{setup_table_pattern}}
),
t as (
  select table_name,
         concat(split_part({{setup_source_schema}}, '.', 1), '.', split_part({{setup_source_schema}}, '.', 2), '.', table_name, '(',
                concat_ws(', ', transform(array_sort(collect_list(struct(ordinal_position, col))), x -> x.col)), ')') as line
  from cols group by table_name
  order by table_name
  limit 150
),
d as (
  select count(*) as n_tables, left(concat_ws('\n', transform(array_sort(collect_list(struct(table_name, line))), x -> x.line)), 12000) as digest
  from t
),
p as (
  select case when n_tables = 0 then raise_error(concat('no tables match ', {{setup_table_pattern}}, ' in ', {{setup_source_schema}}))
              else digest end as digest
  from d
)
select uuid() as run_id, {{setup_source_schema}} as source_schema, p.digest, {{llm_endpoint}} as model, current_timestamp() as generated_at,
       ai_query({{llm_endpoint}},
                concat('You draft SQL for a data engineer to review. Nothing you write will be run automatically. ',
                       'Below is a list of tables with their columns, and a target contract of three views. ',
                       'For each target, write ONE Databricks SQL SELECT statement that produces exactly the contract columns, with the contract names and types, one row per campaign per day. ',
                       'Use fully qualified table names <catalog>.<schema>.<table>. Use only tables and columns from the list. Do not write CREATE, INSERT or any other statement. Do not end with a semicolon. ',
                       'Rules: spend is media cost in one currency; convert micros to units. Platform conversions are what the ad platform reports, dated by the day they happened. ',
                       'Booked conversions are what the company''s own records credit to a campaign, dated by the day of the lead or click that produced them. ',
                       'Keep the CRM''s own campaign ID in campaign_id of the booked view; do not try to translate it. ',
                       'An ad platform stats table that has both a cost column and a conversions column feeds both input_spend and input_platform_conversions. ',
                       'Draft all three input views first. Never invent a join key, match missing keys, or use OR to infer a campaign match. ',
                       case when {{setup_inputs_only}} = 'yes' then 'Only return the three input SELECTs and short notes. Do not draft any joins between CRM and ad campaigns. '
                            else 'For campaign_map_sql return an empty string unless BOTH the CRM and ad campaign tables have a shared key. If they do, return crm_campaign_id and source_campaign_id using one INNER JOIN on that key. '
                       end,
                       'Alias every output column with AS to its contract name. Keep every statement short and plain: one SELECT with joins if needed, no UNION, no subquery in WHERE, at most 800 characters. ',
                       'If a target cannot be built from the listed tables, return an empty string for it and say why in notes. ',
                       'In notes, briefly state assumptions and missing columns in at most 300 characters. Do not describe any number as real or true.',
                       '\n\nTables:\n', p.digest,
                       '\n\nContract:\n',
                       'input_spend(campaign_id STRING, channel STRING, date DATE, spend DOUBLE): campaign x day. Media cost in one currency. channel is free text.\n',
                       'input_platform_conversions(campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE): campaign x day. What the ad platform reports. value may be NULL.\n',
                       'input_booked_conversions(campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE): campaign x day. What the company''s own records (CRM) credit to the campaign, with the CRM campaign ID. value is the money value, in the same currency as spend (pipeline value in B2B).\n',
                       'campaign_id must match between input_spend and input_platform_conversions. In input_booked_conversions, use the campaign ID the CRM carries. Missing days count as zero.'),
                responseFormat => case when {{setup_inputs_only}} = 'yes'
                  then '{"type":"json_schema","json_schema":{"name":"drafts","schema":{"type":"object","properties":{"input_spend_sql":{"type":"string"},"input_platform_conversions_sql":{"type":"string"},"input_booked_conversions_sql":{"type":"string"},"notes":{"type":"string"}},"required":["input_spend_sql","input_platform_conversions_sql","input_booked_conversions_sql","notes"],"additionalProperties":false},"strict":true}}'
                  else '{"type":"json_schema","json_schema":{"name":"drafts","schema":{"type":"object","properties":{"input_spend_sql":{"type":"string"},"input_platform_conversions_sql":{"type":"string"},"input_booked_conversions_sql":{"type":"string"},"campaign_map_sql":{"type":"string"},"notes":{"type":"string"}},"required":["input_spend_sql","input_platform_conversions_sql","input_booked_conversions_sql","campaign_map_sql","notes"],"additionalProperties":false},"strict":true}}' end,
                modelParameters => named_struct('max_tokens', 1500, 'temperature', 0.0),
                failOnError => false) as response
from p;

-- Four drafts per run. A trailing semicolon is trimmed; any other semicolon stays and validation rejects the draft.
insert into setup_drafts
select uuid(), r.run_id, t.target_object,
       case when {{setup_inputs_only}} = 'yes' and t.target_object = 'campaign_map' then ''
            else regexp_replace(trim(coalesce(get_json_object(r.response.result, concat('$.', t.json_key)), '')), '[;\\s]+$', '') end,
       case when try_parse_json(r.response.result) is null
            then 'The model output is not valid JSON (it may be cut off at max_tokens), so no draft was kept. The raw output is in setup_agent_raw. Run the setup job again.'
            when {{setup_inputs_only}} = 'yes' and t.target_object = 'campaign_map'
            then 'Mapping deferred on retry. Review campaign links separately.'
            else get_json_object(r.response.result, '$.notes') end,
       r.source_schema, r.digest, r.model, r.generated_at, 'not_checked', cast(null as string), cast(null as string), cast(null as timestamp)
from setup_agent_raw r
cross join (values ('input_spend', 'input_spend_sql'), ('input_platform_conversions', 'input_platform_conversions_sql'),
                   ('input_booked_conversions', 'input_booked_conversions_sql'), ('campaign_map', 'campaign_map_sql')) as t(target_object, json_key)
where case when r.response.errorMessage is not null then raise_error(concat('setup agent model call failed: ', r.response.errorMessage))
           when r.response.result is null then raise_error('setup agent model call returned no result')
           else true end;
