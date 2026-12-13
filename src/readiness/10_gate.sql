-- Readiness gate: the input checks, as SQL on the warehouse. The build job runs this file as the readiness_gate task,
-- after the mapping task and before gold. The runner (src/nd_runner.py) runs it in the core and gate stages. See
-- docs/readiness.md.
--
-- readiness_measures  one row: every measured value and every threshold as a column (the validation-table pattern).
-- readiness_report    one row per check, for people, the dashboard, Genie and the alerts. It is written before the gate
--                     statement, so it holds the result also when the gate fails.
-- The last statement is the gate. It raises an error that names every failed hard check, so the task and the build job
-- fail before the model is built. Without a failure it returns one line: the pass and warn counts.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table readiness_measures
COMMENT 'One row: every input-check measure and its threshold. Read readiness_report instead; this is the validation table behind it.'
AS
WITH prm AS (
  -- primary_outcome and maturity_days may be 'auto'; they are resolved below (res, mat).
  SELECT lower(trim({{maturity_days}})) AS maturity_param, lower(trim({{primary_outcome}})) AS primary_param,
         {{value_label}} AS value_label, {{booked_label}} AS booked_label,
         CAST({{min_match_rate}} AS DOUBLE) AS min_match_rate, CAST({{min_date_coverage}} AS DOUBLE) AS min_date_coverage,
         CAST({{min_period_days}} AS INT) AS min_period_days, CAST({{tieout_tolerance}} AS DOUBLE) AS tieout_tolerance
),
sp AS (SELECT campaign_id, date, spend FROM input_spend),
pl AS (SELECT campaign_id, date, conversions, value FROM input_platform_conversions),
bk AS (SELECT campaign_id, crm_campaign_id, date, conversions, value, map_method FROM input_booked_mapped),
s_agg AS (
  SELECT count(*) AS n_spend_rows, count_if(campaign_id IS NULL OR date IS NULL) AS null_rows, count_if(spend < 0) AS neg_rows,
         max(date) AS last_any, min(date) FILTER (WHERE spend > 0) AS spend_first_date, max(date) FILTER (WHERE spend > 0) AS spend_last_date
  FROM sp
),
p_agg AS (
  SELECT count(*) AS n_platform_rows, count_if(campaign_id IS NULL OR date IS NULL) AS null_rows,
         count_if(conversions < 0 OR value < 0) AS neg_rows, max(date) AS last_any
  FROM pl
),
b_agg AS (
  SELECT count(*) AS n_booked_rows, count_if(crm_campaign_id IS NULL OR date IS NULL) AS null_rows,
         count_if(conversions < 0 OR value < 0) AS neg_rows, max(date) AS last_any
  FROM bk
),
c0 AS (
  SELECT prm.*, s.n_spend_rows, p.n_platform_rows, b.n_booked_rows,
         s.null_rows + p.null_rows + b.null_rows AS null_key_rows,
         s.neg_rows + p.neg_rows + b.neg_rows AS negative_rows,
         greatest(s.last_any, p.last_any, b.last_any) AS last_day,
         s.spend_first_date, s.spend_last_date
  FROM prm CROSS JOIN s_agg s CROSS JOIN p_agg p CROSS JOIN b_agg b
),
-- maturity_days = auto: a coarse scan of eight cutoffs (the last day minus N days). For each N, the immature_cohorts
-- ratio at that cutoff and the days with spend up to it. The smallest N with a ratio of at least 0.90 and enough days
-- wins; else the N with the highest ratio among those with enough days; with no platform conversions, 0.
dly AS (
  SELECT date, sum(pc) AS pc, sum(bc) AS bc, sum(sp) AS sp
  FROM (SELECT date, conversions AS pc, 0D AS bc, 0D AS sp FROM pl
        UNION ALL SELECT date, 0D, conversions, 0D FROM bk WHERE campaign_id IS NOT NULL
        UNION ALL SELECT date, 0D, 0D, spend FROM sp)
  WHERE date IS NOT NULL
  GROUP BY date
),
scan AS (
  SELECT n.n,
         CASE WHEN count_if(d.sp > 0 AND d.date <= date_sub(c0.last_day, n.n)) >= 42 THEN
           (sum(CASE WHEN d.date > date_sub(c0.last_day, n.n + 14) AND d.date <= date_sub(c0.last_day, n.n) THEN d.bc END)
            / sum(CASE WHEN d.date > date_sub(c0.last_day, n.n + 14) AND d.date <= date_sub(c0.last_day, n.n) THEN d.pc END))
           / nullif(sum(CASE WHEN d.date <= date_sub(c0.last_day, n.n + 14) THEN d.bc END)
                    / sum(CASE WHEN d.date <= date_sub(c0.last_day, n.n + 14) THEN d.pc END), 0) END AS ratio,
         count_if(d.sp > 0 AND d.date <= date_sub(c0.last_day, n.n)) AS days_n
  FROM (SELECT explode(array(0, 7, 14, 21, 30, 45, 60, 90)) AS n) n CROSS JOIN c0 CROSS JOIN dly d
  GROUP BY n.n
),
pcv AS (SELECT coalesce(sum(conversions), 0) AS platform_total FROM pl),
mat AS (
  SELECT coalesce(
           CASE WHEN max(pcv.platform_total) = 0 THEN 0 END,
           min(scan.n) FILTER (WHERE scan.ratio >= 0.90 AND scan.days_n >= prm.min_period_days),
           max_by(scan.n, scan.ratio) FILTER (WHERE scan.ratio IS NOT NULL AND scan.days_n >= prm.min_period_days),
           0) AS auto_days,
         concat_ws(', ', transform(array_sort(collect_list(named_struct('n', scan.n, 'r', scan.ratio))),
                                   x -> concat(x.n, ' d ', coalesce(concat(format_number(100 * x.r, 0), '%'), 'n/a')))) AS scan_text
  FROM scan CROSS JOIN prm CROSS JOIN pcv
),
res AS (
  SELECT CASE WHEN prm.primary_param = 'auto'
              THEN CASE WHEN (SELECT coalesce(sum(value), 0) FROM bk WHERE campaign_id IS NOT NULL) > 0 THEN 'value' ELSE 'booked' END
              ELSE prm.primary_param END AS primary_outcome,
         CASE WHEN prm.primary_param = 'auto' THEN 'auto' ELSE 'set' END AS primary_outcome_source,
         CASE WHEN prm.maturity_param = 'auto' THEN mat.auto_days ELSE CAST(prm.maturity_param AS INT) END AS maturity_days,
         CASE WHEN prm.maturity_param = 'auto' THEN 'auto' ELSE 'set' END AS maturity_source,
         mat.scan_text AS maturity_scan
  FROM prm CROSS JOIN mat
),
c AS (
  SELECT c0.*, res.*,
         CASE WHEN res.primary_outcome = 'value' THEN c0.value_label ELSE c0.booked_label END AS outcome_label,
         date_sub(c0.last_day, res.maturity_days) AS cutoff
  FROM c0 CROSS JOIN res
),
-- Spend per day: coverage and the mature window.
sd AS (SELECT date, sum(spend) AS spend FROM sp WHERE date IS NOT NULL GROUP BY date),
days AS (
  SELECT count_if(sd.spend > 0) AS spend_days,
         count_if(sd.spend > 0 AND sd.date <= c.cutoff) AS period_days
  FROM sd CROSS JOIN c
),
-- Booked outcome in the outcome unit, mature window: mapped, all, and marked not_paid.
mr AS (
  SELECT sum(CASE WHEN bk.campaign_id IS NOT NULL THEN CASE WHEN c.primary_outcome = 'value' THEN bk.value ELSE bk.conversions END END) AS mapped,
         sum(CASE WHEN c.primary_outcome = 'value' THEN bk.value ELSE bk.conversions END) AS all_out,
         sum(CASE WHEN bk.map_method = 'not_paid' THEN CASE WHEN c.primary_outcome = 'value' THEN bk.value ELSE bk.conversions END END) AS not_paid
  FROM bk CROSS JOIN c
  WHERE bk.date <= c.cutoff
),
tie AS (SELECT count(*) AS tieout_rows, max(rel_diff) AS tieout_max_rel_diff FROM readiness_tieout),
-- Per spend campaign: mature spend, recent spend, mapped booked outcome in the mature window.
camp_s AS (
  SELECT sp.campaign_id,
         sum(CASE WHEN sp.date <= c.cutoff THEN sp.spend END) AS mature_spend,
         sum(CASE WHEN sp.date > date_sub(c.spend_last_date, 14) AND sp.date <= c.spend_last_date THEN sp.spend END) AS recent_spend
  FROM sp CROSS JOIN c
  WHERE sp.campaign_id IS NOT NULL
  GROUP BY sp.campaign_id
),
camp_b AS (
  SELECT bk.campaign_id, sum(bk.conversions) AS booked, sum(bk.value) AS booked_value
  FROM bk CROSS JOIN c
  WHERE bk.campaign_id IS NOT NULL AND bk.date <= c.cutoff
  GROUP BY bk.campaign_id
),
camp AS (
  SELECT sum(s.mature_spend) FILTER (WHERE s.mature_spend > 0) AS mature_spend,
         sum(s.mature_spend) FILTER (WHERE s.mature_spend > 0 AND coalesce(b.booked, 0) = 0 AND coalesce(b.booked_value, 0) = 0) AS no_booking_spend,
         count_if(s.mature_spend > 0 AND coalesce(s.recent_spend, 0) <= 0) AS paused_campaigns,
         sum(s.mature_spend) FILTER (WHERE s.mature_spend > 0 AND coalesce(s.recent_spend, 0) <= 0) AS paused_spend
  FROM camp_s s LEFT JOIN camp_b b USING (campaign_id)
),
-- Booked share (mapped booked / platform conversions) of the newest 14 mature days against the earlier mature days.
lagw AS (
  SELECT sum(CASE WHEN x.date > date_sub(c.cutoff, 14) THEN x.bc END) / sum(CASE WHEN x.date > date_sub(c.cutoff, 14) THEN x.pc END) AS recent_share,
         sum(CASE WHEN x.date <= date_sub(c.cutoff, 14) THEN x.bc END) / sum(CASE WHEN x.date <= date_sub(c.cutoff, 14) THEN x.pc END) AS earlier_share
  FROM (SELECT date, conversions AS pc, 0D AS bc FROM pl
        UNION ALL
        SELECT date, 0D AS pc, conversions AS bc FROM bk WHERE campaign_id IS NOT NULL) x
  CROSS JOIN c
  WHERE x.date <= c.cutoff
),
unm AS (SELECT count(*) AS unmatched_booked_campaigns FROM unmatched_campaigns WHERE side = 'booked_no_spend'),
autom AS (SELECT count(*) AS auto_approved_mappings FROM campaign_map WHERE approved_by LIKE 'auto:%')
SELECT
  c.last_day AS as_of_date, c.cutoff AS mature_through, c.spend_first_date, c.spend_last_date,
  c.n_spend_rows, c.n_platform_rows, c.n_booked_rows, c.null_key_rows, c.negative_rows,
  CAST(coalesce(mr.mapped, 0) / nullif(coalesce(mr.all_out, 0) - coalesce(mr.not_paid, 0), 0) AS DOUBLE) AS booked_match_rate,
  CAST(days.spend_days / nullif(datediff(c.spend_last_date, c.spend_first_date) + 1, 0) AS DOUBLE) AS date_coverage,
  CAST(days.period_days AS INT) AS period_days,
  tie.tieout_rows, CAST(tie.tieout_max_rel_diff AS DOUBLE) AS tieout_max_rel_diff,
  CAST(coalesce(camp.no_booking_spend, 0) / nullif(camp.mature_spend, 0) AS DOUBLE) AS spend_no_booking_share,
  CAST(CASE WHEN days.period_days >= 42 THEN lagw.recent_share / nullif(lagw.earlier_share, 0) END AS DOUBLE) AS lag_recent_ratio,
  camp.paused_campaigns, CAST(coalesce(camp.paused_spend, 0) / nullif(camp.mature_spend, 0) AS DOUBLE) AS paused_spend_share,
  unm.unmatched_booked_campaigns, autom.auto_approved_mappings,
  c.min_match_rate, c.min_date_coverage, c.min_period_days, c.tieout_tolerance,
  c.primary_outcome, c.outcome_label, c.booked_label,
  c.primary_outcome_source, c.maturity_days, c.maturity_source, c.maturity_scan
FROM c CROSS JOIN days CROSS JOIN mr CROSS JOIN tie CROSS JOIN camp CROSS JOIN lagw CROSS JOIN unm CROSS JOIN autom;

create or replace table readiness_report
COMMENT 'One row per input check of the last build: severity (hard or soft), measured value, threshold, status (pass, warn, fail), a plain-language detail and, when the check does not pass, the next step. Written even when the gate fails. The last statement of this file fails the build task when a hard check fails.'
AS
SELECT r.*,
       CASE WHEN r.status = 'pass' THEN CAST(NULL AS STRING) ELSE CASE r.check_id
         WHEN 'inputs_not_empty' THEN 'Fix the view or table that is empty. Check its filters and dates.'
         WHEN 'no_null_keys' THEN 'Fill or drop the rows with no campaign_id or date in your view.'
         WHEN 'no_negative_values' THEN 'Find refunds or corrections stored as negative rows. Net them per day, or drop them.'
         WHEN 'booked_match_rate' THEN 'Map the large campaigns in unmatched_campaigns (side booked_no_spend) in step 4 of the Company setup notebook, or mark them not paid.'
         WHEN 'date_coverage' THEN 'Find the missing days in input_spend. A connector gap or a date filter is the usual cause.'
         WHEN 'time_window' THEN 'Load more history, or lower maturity_days if your booked outcomes arrive sooner.'
         WHEN 'crm_tieout' THEN 'Compare your booked view with the CRM report. Look for a filter, a stage rule or a date rule that differs.'
         WHEN 'spend_without_bookings' THEN 'Read unmatched_campaigns (side spend_no_booked). Map the campaigns whose booked outcomes sit under another ID.'
         WHEN 'immature_cohorts' THEN 'Raise maturity_days, or set it to auto, so that plans leave out the days whose booked outcomes are not complete.'
         WHEN 'paused_campaigns' THEN 'Check in the ad platform whether these campaigns ended. If they will not run again, leave them out of input_spend.'
         WHEN 'unmatched_queue' THEN 'Tick the mapping proposals in step 4 of the Company setup notebook, or mark the campaigns not paid.'
         WHEN 'auto_approved_mappings' THEN 'Review the campaign_map rows approved by auto:, or clear map_auto_approve_threshold.'
       END END AS next_step
FROM (
SELECT 'inputs_not_empty' AS check_id, 'hard' AS severity,
       CAST(least(n_spend_rows, n_platform_rows, n_booked_rows) AS DOUBLE) AS value, 1D AS threshold,
       CASE WHEN n_spend_rows > 0 AND n_platform_rows > 0 AND n_booked_rows > 0 THEN 'pass' ELSE 'fail' END AS status,
       concat('input_spend has ', n_spend_rows, ' rows, input_platform_conversions ', n_platform_rows, ' and input_booked_conversions ',
              n_booked_rows, '. Each needs at least 1.') AS detail,
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'no_null_keys', 'hard', CAST(null_key_rows AS DOUBLE), 0D,
       CASE WHEN null_key_rows = 0 THEN 'pass' ELSE 'fail' END,
       concat(null_key_rows, ' input rows have no campaign_id or no date. There must be none.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'no_negative_values', 'hard', CAST(negative_rows AS DOUBLE), 0D,
       CASE WHEN negative_rows = 0 THEN 'pass' ELSE 'fail' END,
       concat(negative_rows, ' input rows have negative spend, conversions or value. There must be none.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'booked_match_rate', 'hard', booked_match_rate, min_match_rate,
       CASE WHEN coalesce(booked_match_rate, 0) >= min_match_rate THEN 'pass' ELSE 'fail' END,
       concat(format_number(100 * coalesce(booked_match_rate, 0), 1), '% of ', case when lower(outcome_label) like 'booked %' then outcome_label else concat('booked ', outcome_label) end,
              ' in the mature window map to a spend campaign. The minimum is ', format_number(100 * min_match_rate, 0), '%.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'date_coverage', 'hard', date_coverage, min_date_coverage,
       CASE WHEN coalesce(date_coverage, 0) >= min_date_coverage THEN 'pass' ELSE 'fail' END,
       concat(format_number(100 * coalesce(date_coverage, 0), 1), '% of the days from ', coalesce(CAST(spend_first_date AS STRING), 'none'),
              ' to ', coalesce(CAST(spend_last_date AS STRING), 'none'), ' have spend. The minimum is ', format_number(100 * min_date_coverage, 0), '%.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'time_window', 'hard', CAST(period_days AS DOUBLE), CAST(min_period_days AS DOUBLE),
       CASE WHEN coalesce(period_days, 0) >= min_period_days THEN 'pass' ELSE 'fail' END,
       concat('The mature window has ', coalesce(period_days, 0), ' days with spend, through ', coalesce(CAST(mature_through AS STRING), 'none'),
              '. The minimum is ', min_period_days, ' days.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'crm_tieout', 'hard', tieout_max_rel_diff, tieout_tolerance,
       CASE WHEN tieout_rows = 0 OR coalesce(tieout_max_rel_diff, 1e9) <= tieout_tolerance THEN 'pass' ELSE 'fail' END,
       CASE WHEN tieout_rows = 0 THEN 'no CRM reference supplied'
            ELSE concat('The largest gap against the ', tieout_rows, ' CRM reference rows is ', format_number(100 * coalesce(tieout_max_rel_diff, 1e9), 1),
                        '%. The limit is ', format_number(100 * tieout_tolerance, 1), '%.') END,
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'spend_without_bookings', 'soft', spend_no_booking_share, 0.10D,
       CASE WHEN coalesce(spend_no_booking_share, 0) <= 0.10 THEN 'pass' ELSE 'warn' END,
       concat(format_number(100 * coalesce(spend_no_booking_share, 0), 1), '% of mature spend went to campaigns with no mapped ',
              case when lower(booked_label) like 'booked %' then booked_label else concat('booked ', booked_label) end, '. The warning level is above 10%.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'immature_cohorts', 'soft', lag_recent_ratio, 0.80D,
       CASE WHEN lag_recent_ratio IS NULL OR lag_recent_ratio >= 0.80 THEN 'pass' ELSE 'warn' END,
       concat('maturity_days = ', maturity_days, ' (', maturity_source, '). ',
              CASE WHEN maturity_source = 'auto' THEN concat('Ratio by cutoff: ', maturity_scan, '. ') ELSE '' END,
              CASE WHEN lag_recent_ratio IS NULL THEN 'Not measured: the mature window has fewer than 42 days with spend, or no platform conversions.'
                   ELSE concat('The booked share of the newest 14 mature days is ', format_number(100 * lag_recent_ratio, 0),
                               '% of the booked share of the earlier mature days. The warning level is below 80%.') END),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'paused_campaigns', 'soft', CAST(paused_campaigns AS DOUBLE), 0D,
       CASE WHEN paused_campaigns = 0 THEN 'pass' ELSE 'warn' END,
       concat(paused_campaigns, ' campaigns with mature spend had no spend in the 14 days to ', coalesce(CAST(spend_last_date AS STRING), 'none'),
              '. They hold ', format_number(100 * coalesce(paused_spend_share, 0), 1), '% of mature spend.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'unmatched_queue', 'soft', CAST(unmatched_booked_campaigns AS DOUBLE), 0D,
       CASE WHEN unmatched_booked_campaigns = 0 THEN 'pass' ELSE 'warn' END,
       concat(unmatched_booked_campaigns, ' CRM campaigns have ', case when lower(booked_label) like 'booked %' then booked_label else concat('booked ', booked_label) end,
              ' but no mapped ad campaign. Map them in campaign_map or mark them not_paid. See unmatched_campaigns.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'auto_approved_mappings', 'soft', CAST(auto_approved_mappings AS DOUBLE), 0D,
       CASE WHEN auto_approved_mappings = 0 THEN 'pass' ELSE 'warn' END,
       concat(auto_approved_mappings, ' campaign_map rows were approved by the auto-approve threshold, not by a person.'),
       as_of_date, mature_through
FROM readiness_measures
) r;

-- The gate.
select case when n_fail > 0
            then raise_error(concat('Readiness gate failed: ', n_fail, ' hard check', case when n_fail > 1 then 's' else '' end, ' (', failed,
                                    '). The model was not built. Read readiness_report in this schema; docs/readiness.md says what to do for each check.'))
            else concat('readiness gate pass: ', n_pass, ' pass, ', n_warn, ' warn', case when n_warn > 0 then concat(' (', warned, ')') else '' end) end as readiness_gate
from (select count_if(status = 'fail') as n_fail, count_if(status = 'pass') as n_pass, count_if(status = 'warn') as n_warn,
             concat_ws('; ', sort_array(collect_list(case when status = 'fail' then concat(check_id, ': ', detail) end))) as failed,
             concat_ws(', ', sort_array(collect_list(case when status = 'warn' then check_id end))) as warned
      from readiness_report);
