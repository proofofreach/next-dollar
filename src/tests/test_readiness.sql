-- Readiness gate tests, run on every dataset by the verify job. Each statement returns one row and raises an error on
-- failure. The pass message includes the measured value. The gate itself runs in the build (SQL task readiness_gate, src/readiness/10_gate.sql).
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- RD1. The 12 checks, each once: 7 hard, 5 soft.
select case when count(*) <> 12 or count(distinct check_id) <> 12
              or count_if(check_id in ('inputs_not_empty', 'no_null_keys', 'no_negative_values', 'booked_match_rate', 'date_coverage',
                                       'time_window', 'crm_tieout') and severity = 'hard') <> 7
              or count_if(check_id in ('spend_without_bookings', 'immature_cohorts', 'paused_campaigns', 'unmatched_queue',
                                       'auto_approved_mappings') and severity = 'soft') <> 5
            then raise_error(concat('RD1 readiness_report has ', count(*), ' rows: ', concat_ws(', ', collect_list(concat(check_id, ' ', severity)))))
            else concat('RD1 pass: 12 checks, ', count_if(severity = 'hard'), ' hard, ', count_if(severity = 'soft'), ' soft') end as rd1_checks
from readiness_report;

-- RD2. No failed check. The message lists the warnings.
select case when count_if(status = 'fail') > 0
            then raise_error(concat('RD2 failed checks: ', concat_ws('; ', collect_list(concat(check_id, ': ', detail)) filter (where status = 'fail'))))
            else concat('RD2 pass: no failed check; warnings: ', coalesce(nullif(concat_ws('; ', collect_list(concat(check_id, ' (', detail, ')')) filter (where status = 'warn')), ''), 'none')) end as rd2_no_fail
from readiness_report;

-- RD3. Recompute three measures from the inputs and campaign_map_effective; compare with the report.
-- period_days also equals run_settings.period_days.
select case when abs(coalesce(r.match_rate, -1) - coalesce(t.match_rate, -1)) > 1e-6
              then raise_error(concat('RD3 booked_match_rate: report ', r.match_rate, ', recomputed ', t.match_rate))
            when abs(coalesce(r.coverage, -1) - coalesce(t.coverage, -1)) > 1e-6
              then raise_error(concat('RD3 date_coverage: report ', r.coverage, ', recomputed ', t.coverage))
            when r.period_days <> t.period_days or r.period_days <> s.period_days
              then raise_error(concat('RD3 period_days: report ', r.period_days, ', recomputed ', t.period_days, ', run_settings ', s.period_days))
            else concat('RD3 pass: booked_match_rate ', round(t.match_rate, 6), ', date_coverage ', round(t.coverage, 6), ', period_days ', t.period_days) end as rd3_recompute
from (select max(value) filter (where check_id = 'booked_match_rate') as match_rate,
             max(value) filter (where check_id = 'date_coverage') as coverage,
             cast(max(value) filter (where check_id = 'time_window') as int) as period_days
      from readiness_report) r
cross join (
  with d as (
    select greatest((select max(date) from input_spend), (select max(date) from input_platform_conversions),
                    (select max(date) from input_booked_conversions)) as last_day,
           (select min(date) from input_spend where spend > 0) as first_spend,
           (select max(date) from input_spend where spend > 0) as last_spend
  ),
  c as (select d.*, date_sub(d.last_day, (select maturity_days from run_settings)) as cutoff from d),
  b as (
    select case when (select primary_outcome from run_settings) = 'value' then b.value else b.conversions end as u, e.source_campaign_id, e.map_method
    from input_booked_conversions b
    left join campaign_map_effective e on e.crm_campaign_id = b.campaign_id
    cross join c
    where b.date <= c.cutoff
  ),
  sd as (select date, sum(spend) as spend from input_spend group by date)
  select coalesce(sum(u) filter (where source_campaign_id is not null), 0)
           / nullif(coalesce(sum(u), 0) - coalesce(sum(u) filter (where map_method = 'not_paid'), 0), 0) as match_rate,
         (select count_if(spend > 0) from sd) / (select datediff(last_spend, first_spend) + 1 from c) as coverage,
         cast((select count_if(sd.spend > 0 and sd.date <= c.cutoff) from sd cross join c) as int) as period_days
  from b
) t
cross join (select period_days from run_settings) s;

-- RD4. Status agrees with value and threshold for the three threshold checks; readiness_measures has one row.
select case when count_if((coalesce(value, 0) >= threshold) <> (status = 'pass')) > 0
              then raise_error(concat('RD4 status disagrees with value and threshold: ',
                                      concat_ws('; ', collect_list(concat(check_id, ' ', value, ' ', threshold, ' ', status)))))
            when (select count(*) from readiness_measures) <> 1 then raise_error('RD4 readiness_measures does not have one row')
            else concat('RD4 pass: ', concat_ws('; ', collect_list(concat(check_id, ' ', round(value, 4), ' vs ', threshold, ' ', status))),
                        '; readiness_measures 1 row') end as rd4_status
from readiness_report
where check_id in ('booked_match_rate', 'date_coverage', 'time_window');

-- RD5. Wording guard: no detail calls a number real or true (same regex as C14), and no detail says "booked booked".
select case when count_if(detail rlike '(?i)\\b(real|true)\\b') > 0
            then raise_error(concat('RD5 detail uses real or true: ', max(detail) filter (where detail rlike '(?i)\\b(real|true)\\b')))
            when count_if(lower(detail) like '%booked booked%') > 0
            then raise_error(concat('RD5 detail says booked booked: ', max(detail) filter (where lower(detail) like '%booked booked%')))
            else concat('RD5 pass: ', count(*), ' details, none says real or true or booked booked') end as rd5_wording
from readiness_report;

-- RD6. Demo only: unmatched_queue warns with 4 campaigns; every other check passes.
select case when {{dataset}} <> 'demo' then 'RD6 skipped: demo only'
            when max(value) filter (where check_id = 'unmatched_queue') <> 4 or max(status) filter (where check_id = 'unmatched_queue') <> 'warn'
              or count_if(check_id <> 'unmatched_queue' and status <> 'pass') > 0
            then raise_error(concat('RD6 demo statuses: ', concat_ws(', ', collect_list(concat(check_id, ' ', status, ' ', value)))))
            else concat('RD6 pass: unmatched_queue warn with 4 campaigns; 11 checks pass; booked match rate ',
                        round(max(value) filter (where check_id = 'booked_match_rate'), 4)) end as rd6_demo
from readiness_report;

-- RD7. Every check that fails or warns has a next step; no next step says real or true.
select case when count_if(status <> 'pass' and coalesce(next_step, '') = '') > 0
              then raise_error(concat('RD7 checks with no next step: ', concat_ws(', ', collect_list(check_id) filter (where status <> 'pass' and coalesce(next_step, '') = ''))))
            when count_if(next_step rlike '(?i)\\b(real|true)\\b') > 0 then raise_error('RD7 a next step says real or true')
            when count_if(status = 'pass' and next_step is not null) > 0 then raise_error('RD7 a passing check has a next step')
            else concat('RD7 pass: ', count_if(status <> 'pass'), ' checks that do not pass, each with a next step') end as rd7_next_step
from readiness_report;
