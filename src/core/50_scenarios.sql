-- Reference scenarios for the dashboard, computed by the same functions Genie calls (one implementation).
-- "Next 10%" = add 10% of current spend. b = 0.3 / 0.5 / 0.7 bracket the assumption.
-- optimize_on 'primary' resolves to run_settings.primary_outcome. When the primary outcome is booked, the 'booked'
-- rows would repeat the primary rows, so they are skipped (12 rows); when it is value all 18 rows are kept.
-- All 18 summaries come from one budget_summary_many call, so plans that share b and objective share one grid.
-- scenario_id: 0-8 rebalance, 9-17 next_10pct; b = 0.3, 0.5, 0.7 in blocks of three; objective primary, platform, booked.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table scenario_summary
comment 'Reference what-ifs from budget_summary: rebalance (same budget) and next_10pct (+10% of current spend), planned on the primary outcome, on booked conversions and on the platform count, at b = 0.3, 0.5, 0.7. Default caps 50-150%. Scored on the primary outcome. 18 rows when the primary outcome is value, 12 when it is booked.'
as
select case when s.scenario_id < 9 then 'rebalance' else 'next_10pct' end as scenario,
       element_at(array(0.3d, 0.5d, 0.7d), cast(s.scenario_id div 3 as int) % 3 + 1) as elasticity,
       s.* except (scenario_id)
from budget_summary_many(transform(sequence(0, 17), i -> named_struct(
  'scenario_id', i, 'extra_budget', 0d, 'elasticity', element_at(array(0.3d, 0.5d, 0.7d), cast(i div 3 as int) % 3 + 1),
  'max_scale', 1.5d, 'min_scale', 0.5d, 'optimize_on', element_at(array('primary', 'platform', 'booked'), i % 3 + 1),
  'extra_pct', case when i >= 9 then 0.10d end, 'score_on', cast(null as string)))) s
where not ((select primary_outcome from run_settings) = 'booked' and s.scenario_id % 3 = 2);

create or replace table rebalance_plan
comment 'Per-campaign rebalance of the current budget at b = 0.5, default caps, planned on the primary outcome in run_settings.'
as
select * from plan_budget(0, 0.5, 1.5, 0.5);

create or replace table brief_next_10pct
comment 'Decision brief for adding 10%, primary objective, default caps. Stored for the dashboard.'
as
select * from budget_brief(extra_pct => 0.10);

-- AI isolation support (src/tests/test_ai_isolation.sql, scripts/test_ai_isolation.sh). Tests compare the plan objects
-- value by value, not by hash: two builds of the same Criteo data differ by up to 1e-13, because the summation order of
-- doubles changes when silver is rebuilt, and a hash of rounded values still flips when a value sits on a rounding edge.
-- iso_check_sql returns the text of one query; run it with EXECUTE IMMEDIATE. The query joins two relations on their
-- key columns and compares every other column: numbers within 1e-9 relative (abs(a - b) <= 1e-9 * greatest(1, |a|, |b|)),
-- everything else exactly, NULLs equal. Row counts must match. On a difference it raises an error that names the first
-- rows and columns. The column list comes from relation b, which must be a table in the current schema.
create or replace function iso_check_sql(label STRING, a STRING, b STRING, keys STRING) returns STRING
comment 'Test helper: the text of a query that compares relation a with table b row by row on the key columns (comma-separated), numbers within 1e-9 relative, other columns exactly. It raises an error on any difference. Run it with EXECUTE IMMEDIATE.'
return (
  with cols as (
    select column_name as c, ordinal_position as pos,
           upper(data_type) rlike '^(DOUBLE|FLOAT|INT|INTEGER|BIGINT|LONG|SMALLINT|SHORT|TINYINT|BYTE|DECIMAL.*)$' as num,
           array_contains(split(keys, ','), column_name) as is_key
    from system.information_schema.columns
    where table_catalog = current_catalog() and table_schema = current_schema() and table_name = lower(b)
  ),
  parts as (
    select
      concat_ws(', ', transform(array_sort(collect_list(case when is_key then named_struct('pos', pos, 's', concat('coalesce(a.`', c, '`, b.`', c, '`) as `', c, '`')) end)), x -> x.s)) as key_sel,
      concat_ws(' and ', transform(array_sort(collect_list(case when is_key then named_struct('pos', pos, 's', concat('a.`', c, '` <=> b.`', c, '`')) end)), x -> x.s)) as key_on,
      concat_ws(', ', transform(array_sort(collect_list(case when is_key then named_struct('pos', pos, 's', concat('\'', c, '\', `', c, '`')) end)), x -> x.s)) as key_struct,
      concat_ws(', ', transform(array_sort(collect_list(case when not is_key then named_struct('pos', pos, 's',
        case when num then concat('case when not coalesce(a.`', c, '` <=> b.`', c, '` or abs(a.`', c, '` - b.`', c, '`) <= 1e-9 * greatest(1, abs(a.`', c, '`), abs(b.`', c, '`)), false) then \'', c, '\' end')
             else concat('case when not (a.`', c, '` <=> b.`', c, '`) then \'', c, '\' end') end) end)), x -> x.s)) as bad_cols,
      count_if(is_key) as n_keys
    from cols
  )
  select case when n_keys <> size(split(keys, ',')) then raise_error(concat('iso_check_sql: key columns ', keys, ' not all found in ', b))
              else concat(
    'with a as (select *, true as __in from ', a, '), b as (select *, true as __in from ', b, '), ',
    'j as (select ', key_sel, ', a.__in as in_a, b.__in as in_b, array_compact(array(', bad_cols, ')) as bad_cols from a full outer join b on ', key_on, '), ',
    's as (select count_if(in_a) as n_a, count_if(in_b) as n_b, count_if(in_a is null or in_b is null or size(bad_cols) > 0) as n_bad, ',
    'to_json(slice(collect_list(case when in_a is null or in_b is null or size(bad_cols) > 0 then named_struct(', key_struct,
    ', \'only_in\', case when in_a is null then \'', b, '\' when in_b is null then \'', a, '\' end, \'columns\', bad_cols) end), 1, 5)) as first_bad from j) ',
    'select case when n_bad > 0 or n_a <> n_b then raise_error(concat(\'', label, ' ', a, ' differs from ', b, ': \', n_bad, \' rows differ (\', n_a, \' vs \', n_b, \' rows); first: \', first_bad)) ',
    'else concat(\'', label, ' pass: ', a, ' = ', b, ' within 1e-9 (\', n_a, \' rows)\') end as result from s') end
  from parts
);

-- Build snapshots: shallow clones (metadata only) of the five plan objects at the end of the build. The verify job
-- compares the live tables with them after the AI stage (test AI2).
create or replace table build_snapshot_campaign_daily shallow clone campaign_daily;
create or replace table build_snapshot_campaign_economics shallow clone campaign_economics;
create or replace table build_snapshot_rebalance_plan shallow clone rebalance_plan;
create or replace table build_snapshot_scenario_summary shallow clone scenario_summary;
create or replace table build_snapshot_brief_next_10pct shallow clone brief_next_10pct;

create or replace table build_fingerprint
comment 'One row per plan object (campaign_daily, campaign_economics, rebalance_plan, scenario_summary, brief_next_10pct): its row count and natural key, taken at the end of the build, with the build time and enable_ai. The values are in the build_snapshot_* clones. Tests compare them to prove that AI proposals change no plan number.'
as
select o.object, o.n_rows, o.key_columns, current_timestamp() as built_at, {{enable_ai}} as enable_ai
from (
  select 'campaign_daily' as object, count(*) as n_rows, 'campaign_id,date' as key_columns from campaign_daily
  union all
  select 'campaign_economics', count(*), 'campaign_id' from campaign_economics
  union all
  select 'rebalance_plan', count(*), 'campaign_id' from rebalance_plan
  union all
  select 'scenario_summary', count(*), 'scenario,optimize_on,score_on,elasticity' from scenario_summary
  union all
  select 'brief_next_10pct', count(*), 'section,seq' from brief_next_10pct
) o;
