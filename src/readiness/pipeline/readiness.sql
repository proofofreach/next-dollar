-- Readiness gate: the input checks, as a Lakeflow pipeline (next-dollar readiness). The build job runs it after the
-- mapping task and before gold. See docs/readiness.md.
--
-- readiness_measures  one row: every measured value and every threshold as a column (the validation-table pattern).
-- readiness_gate      the same row, with one named expectation per check. Hard checks use ON VIOLATION FAIL UPDATE, so
--                     a failed hard check fails the pipeline update, the readiness_gate job task and the build job.
-- readiness_report    one row per check, for people, the dashboard, Genie and the alerts. It has no expectation, so it
--                     is written even when the gate fails.
--
-- Pipeline files differ from the SQL file tasks: a pipeline does not replace double-brace placeholders. It reads job
-- parameters with named-parameter syntax (:name); the build job pushes its parameters down to the pipeline task, and
-- the pipeline resource holds defaults for a manual run. Values arrive as strings. The pipeline's catalog and schema
-- are the target's, so table names are unqualified. The pass condition of each check in readiness_report is the same
-- expression as its constraint in readiness_gate.

CREATE OR REFRESH MATERIALIZED VIEW readiness_measures
COMMENT 'One row: every input-check measure and its threshold. Read readiness_report instead; this is the validation table behind it.'
AS
WITH prm AS (
  SELECT CAST(:maturity_days AS INT) AS maturity_days, :primary_outcome AS primary_outcome,
         CASE WHEN :primary_outcome = 'value' THEN :value_label ELSE :booked_label END AS outcome_label,
         :booked_label AS booked_label,
         CAST(:min_match_rate AS DOUBLE) AS min_match_rate, CAST(:min_date_coverage AS DOUBLE) AS min_date_coverage,
         CAST(:min_period_days AS INT) AS min_period_days, CAST(:tieout_tolerance AS DOUBLE) AS tieout_tolerance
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
c AS (
  SELECT prm.*, s.n_spend_rows, p.n_platform_rows, b.n_booked_rows,
         s.null_rows + p.null_rows + b.null_rows AS null_key_rows,
         s.neg_rows + p.neg_rows + b.neg_rows AS negative_rows,
         greatest(s.last_any, p.last_any, b.last_any) AS last_day,
         date_sub(greatest(s.last_any, p.last_any, b.last_any), prm.maturity_days) AS cutoff,
         s.spend_first_date, s.spend_last_date
  FROM prm CROSS JOIN s_agg s CROSS JOIN p_agg p CROSS JOIN b_agg b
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
  c.primary_outcome, c.outcome_label, c.booked_label
FROM c CROSS JOIN days CROSS JOIN mr CROSS JOIN tie CROSS JOIN camp CROSS JOIN lagw CROSS JOIN unm CROSS JOIN autom;

CREATE OR REFRESH MATERIALIZED VIEW readiness_gate (
  CONSTRAINT inputs_not_empty           EXPECT (n_spend_rows > 0 AND n_platform_rows > 0 AND n_booked_rows > 0) ON VIOLATION FAIL UPDATE,
  CONSTRAINT no_null_keys               EXPECT (null_key_rows = 0) ON VIOLATION FAIL UPDATE,
  CONSTRAINT no_negative_values         EXPECT (negative_rows = 0) ON VIOLATION FAIL UPDATE,
  CONSTRAINT booked_match_rate_ok       EXPECT (coalesce(booked_match_rate, 0) >= min_match_rate) ON VIOLATION FAIL UPDATE,
  CONSTRAINT date_coverage_ok           EXPECT (coalesce(date_coverage, 0) >= min_date_coverage) ON VIOLATION FAIL UPDATE,
  CONSTRAINT time_window_ok             EXPECT (coalesce(period_days, 0) >= min_period_days) ON VIOLATION FAIL UPDATE,
  CONSTRAINT crm_tieout_ok              EXPECT (tieout_rows = 0 OR coalesce(tieout_max_rel_diff, 1e9) <= tieout_tolerance) ON VIOLATION FAIL UPDATE,
  CONSTRAINT spend_without_bookings_low EXPECT (coalesce(spend_no_booking_share, 0) <= 0.10),
  CONSTRAINT cohorts_look_mature        EXPECT (lag_recent_ratio IS NULL OR lag_recent_ratio >= 0.80),
  CONSTRAINT no_paused_campaigns        EXPECT (paused_campaigns = 0),
  CONSTRAINT no_unmatched_booked        EXPECT (unmatched_booked_campaigns = 0),
  CONSTRAINT no_auto_approved_mappings  EXPECT (auto_approved_mappings = 0)
)
COMMENT 'The gate. Hard checks fail the pipeline update, so the build job stops before the model is built. Read readiness_report for the result of each check.'
AS SELECT * FROM readiness_measures;

CREATE OR REFRESH MATERIALIZED VIEW readiness_report
COMMENT 'One row per input check of the last build: severity (hard or soft), measured value, threshold, status (pass, warn, fail) and a plain-language detail. Written even when the gate fails. Hard failures stop the build.'
AS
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
       concat(format_number(100 * coalesce(booked_match_rate, 0), 1), '% of booked ', outcome_label,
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
       concat(format_number(100 * coalesce(spend_no_booking_share, 0), 1), '% of mature spend went to campaigns with no mapped booked ',
              booked_label, '. The warning level is above 10%.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'immature_cohorts', 'soft', lag_recent_ratio, 0.80D,
       CASE WHEN lag_recent_ratio IS NULL OR lag_recent_ratio >= 0.80 THEN 'pass' ELSE 'warn' END,
       CASE WHEN lag_recent_ratio IS NULL THEN 'Not measured: the mature window has fewer than 42 days with spend, or no platform conversions.'
            ELSE concat('The booked share of the newest 14 mature days is ', format_number(100 * lag_recent_ratio, 0),
                        '% of the booked share of the earlier mature days. The warning level is below 80%.') END,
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
       concat(unmatched_booked_campaigns, ' CRM campaigns have booked ', booked_label,
              ' but no mapped ad campaign. Map them in campaign_map or mark them not_paid. See unmatched_campaigns.'),
       as_of_date, mature_through
FROM readiness_measures
UNION ALL
SELECT 'auto_approved_mappings', 'soft', CAST(auto_approved_mappings AS DOUBLE), 0D,
       CASE WHEN auto_approved_mappings = 0 THEN 'pass' ELSE 'warn' END,
       concat(auto_approved_mappings, ' campaign_map rows were approved by the auto-approve threshold, not by a person.'),
       as_of_date, mature_through
FROM readiness_measures;
