-- AI isolation tests, run on every dataset by the verify job after the AI stage (ai_proposals, stage verify_ai, which
-- first takes the build snapshots with src/tests/00_snapshot.sql). Each statement returns
-- one row and raises an error on failure. They prove that AI proposals change no plan number. scripts/test_ai_isolation.sh
-- runs the full proof: a build with enable_ai=false, the AI helpers, a build with enable_ai=true, then a value-by-value comparison.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- AI1. A live plan computed after the AI stage equals the stored rebalance_plan, value by value (iso_check_sql in
-- src/tests/00_snapshot.sql: numbers within 1e-9 relative, other columns exactly).
create or replace temporary view iso_live_plan as select * from plan_budget(0, 0.5, 1.5, 0.5);
declare or replace variable iso_q string;
set var iso_q = iso_check_sql('AI1', 'iso_live_plan', 'rebalance_plan', 'campaign_id');
execute immediate iso_q;

-- AI2. The plan tables now equal their snapshots taken before the AI stage, row by row on their natural keys.
set var iso_q = iso_check_sql('AI2', 'campaign_daily', 'build_snapshot_campaign_daily', (select key_columns from build_fingerprint where object = 'campaign_daily'));
execute immediate iso_q;
set var iso_q = iso_check_sql('AI2', 'campaign_economics', 'build_snapshot_campaign_economics', (select key_columns from build_fingerprint where object = 'campaign_economics'));
execute immediate iso_q;
set var iso_q = iso_check_sql('AI2', 'rebalance_plan', 'build_snapshot_rebalance_plan', (select key_columns from build_fingerprint where object = 'rebalance_plan'));
execute immediate iso_q;
set var iso_q = iso_check_sql('AI2', 'scenario_summary', 'build_snapshot_scenario_summary', (select key_columns from build_fingerprint where object = 'scenario_summary'));
execute immediate iso_q;
set var iso_q = iso_check_sql('AI2', 'brief_next_10pct', 'build_snapshot_brief_next_10pct', (select key_columns from build_fingerprint where object = 'brief_next_10pct'));
execute immediate iso_q;

-- AI3. No view or function in this schema reads an AI table or calls an AI function.
select case when count(*) > 0
            then raise_error(concat('AI3 these objects depend on AI output: ', concat_ws(', ', collect_list(name))))
            else 'AI3 pass: no view or function mentions an AI table or an AI function' end as ai3_no_dependency
from (
  select table_name as name, view_definition as body from information_schema.views
  where table_catalog = {{catalog}} and table_schema = {{schema}}
  union all
  select routine_name, routine_definition from information_schema.routines
  where specific_catalog = {{catalog}} and specific_schema = {{schema}}
)
where lower(body) rlike 'campaign_map_proposals|campaign_map_candidates|channel_tags|setup_drafts|setup_agent_raw|genie_regression|ai_query|ai_similarity|ai_classify|vector_search';

-- AI4. The proposal step approved nothing (unless the auto-approve threshold is set).
select case when {{map_auto_approve_threshold}} = '' and n > 0
            then raise_error(concat('AI4 ', n, ' campaign_map rows were approved after the build'))
            else concat('AI4 pass: ', n, ' campaign_map rows approved after the build',
                        case when {{map_auto_approve_threshold}} <> '' then ' (auto-approve threshold is set)' else '' end) end as ai4_no_approval
from (select count(*) n from campaign_map where approved_at > (select max(built_at) from build_fingerprint));
