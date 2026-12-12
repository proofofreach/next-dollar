# Readiness gate

The build checks your inputs before it builds the model. The checks run as SQL on the warehouse, in the build job task `readiness_gate` (`src/readiness/10_gate.sql`). The task sits after `mapping` and before `gold`. The Start here notebook runs the same file in its steps 3 to 5.

A **hard** check that fails stops the build. The task fails with an error that names every failed hard check, and `gold` and every later task do not run. A **soft** check only warns. `readiness_report` lists every check, with its value, threshold, status, one plain sentence and, when the check does not pass, the next step. It is written even when the gate fails.

The gate checks the shape, coverage and match rate of your data. It does not check that your attribution is right.

## The checks

"Mature window" means the days up to `mature_through` = the newest date in any input minus `maturity_days`. "Outcome" means booked value when `primary_outcome = value`, else booked conversions.

| Check | Severity | What it measures | Passes when | Variable |
|---|---|---|---|---|
| `inputs_not_empty` | hard | Rows in `input_spend`, `input_platform_conversions` and `input_booked_conversions` | All three have rows | |
| `no_null_keys` | hard | Input rows with no `campaign_id` or no `date` | None | |
| `no_negative_values` | hard | Input rows with negative spend, conversions or value | None | |
| `booked_match_rate` | hard | Share of booked outcome in the mature window that maps to a spend campaign. Outcome you marked `not_paid` is left out of the base. | At least the minimum | `min_match_rate` (0.80) |
| `date_coverage` | hard | Days with spend ÷ days from the first to the last spend day | At least the minimum | `min_date_coverage` (0.90) |
| `time_window` | hard | Days with spend in the mature window | At least the minimum | `min_period_days` (28) |
| `crm_tieout` | hard | Largest relative gap between `input_booked_conversions` and a CRM report you supply in `readiness_reference` | No reference, or gap within tolerance | `tieout_tolerance` (0.02) |
| `spend_without_bookings` | soft | Share of mature spend on campaigns with no mapped booked outcome | At most 10% | |
| `immature_cohorts` | soft | Booked share (booked ÷ platform conversions) of the newest 14 mature days ÷ that of the earlier mature days. Not measured when the mature window has fewer than 42 days. | At least 80%, or not measured | |
| `paused_campaigns` | soft | Campaigns with mature spend and no spend in the 14 days to the last spend day | None | |
| `unmatched_queue` | soft | CRM campaigns with booked outcome and no mapped ad campaign (`unmatched_campaigns`, side `booked_no_spend`) | None | |
| `auto_approved_mappings` | soft | `campaign_map` rows approved by `map_auto_approve_threshold`, not by a person | None | |

Change a hard threshold with `--var`, for example `scripts/install.sh custom --var min_match_rate=0.70`. The `next_step` column of `readiness_report` holds the sentence of the table below for each check that does not pass. A lower threshold lets the build run on less of your booked outcome. Plans then ignore the rest.

## Read the report

```sql
select check_id, severity, status, value, threshold, detail
from <catalog>.<schema>.readiness_report
order by case status when 'fail' then 0 when 'warn' then 1 else 2 end, check_id;
```

`scripts/install.sh` prints each failed or warning check with its detail and its next step, after the build, also when the build fails. The dashboard shows the same table ("Input checks of the last build"), with the next step.

On the demo every check passes except `unmatched_queue`, which warns: 4 CRM campaigns (an event, outbound, partner referrals, a customer webinar) have booked opportunities and no ad campaign. 97.9% of booked pipeline value in the mature window map to a spend campaign.

## What to do when a check fails

| Check | What to do |
|---|---|
| `inputs_not_empty` | Fix the view or table that is empty. Check its filters and dates. |
| `no_null_keys` | Fill or drop the rows with no `campaign_id` or `date` in your view. |
| `no_negative_values` | Find refunds or corrections stored as negative rows. Net them per day, or drop them. |
| `booked_match_rate` | Map the large campaigns in `unmatched_campaigns` (side `booked_no_spend`) in step 4 of the Start here notebook, or mark them not paid. See [mapping.md](mapping.md). |
| `date_coverage` | Find the missing days in `input_spend`. A connector gap or a date filter is the usual cause. |
| `time_window` | Load more history, or lower `maturity_days` if your booked outcomes arrive sooner. |
| `crm_tieout` | Compare your booked view with the CRM report. Look for a filter, a stage rule or a date rule that differs. |
| `spend_without_bookings` | Read `unmatched_campaigns` (side `spend_no_booked`). Map the campaigns whose booked outcomes sit under another ID. |
| `immature_cohorts` | Raise `maturity_days`, or set it to `auto`, so that plans leave out the days whose booked outcomes are not complete. |
| `paused_campaigns` | Check in the ad platform whether these campaigns ended. If they will not run again, leave them out of `input_spend`. |
| `unmatched_queue` | Tick the mapping proposals in step 4 of the Start here notebook, or mark the campaigns not paid. |
| `auto_approved_mappings` | Review the `campaign_map` rows approved by `auto:`, or clear `map_auto_approve_threshold`. |

If you accept the risk, change the threshold variable. Do not remove the gate.

## CRM tie-out

Add one row per number you trust from a CRM report. `metric` is `booked_conversions` or `booked_value`. The gate sums the same measure over all rows of `input_booked_conversions` with `date` in the period and compares.

```sql
insert into <catalog>.<schema>.readiness_reference values
  ('booked_value', date'2026-07-01', date'2026-07-31', 41250000, 'Salesforce report: Pipeline by lead month');
```

With no reference rows the check passes with the detail "no CRM reference supplied".

## Detected settings: `auto`

`primary_outcome` and `maturity_days` accept `auto`. The `custom` target uses `auto` for both. `demo` and `criteo` keep fixed values. `readiness_measures` resolves them, and `run_settings` shows the result and its source (`set` or `auto`).

- `primary_outcome = auto` resolves to `value` when the mapped booked value sums to more than 0, else to `booked`.
- `maturity_days = auto` scans eight cutoffs: the last day minus 0, 7, 14, 21, 30, 45, 60 and 90 days. For each it computes the `immature_cohorts` ratio. It takes the smallest cutoff with a ratio of at least 90% that leaves at least `min_period_days` days with spend. If none qualifies, it takes the cutoff with the highest ratio among those that leave enough days. With no platform conversions it takes 0. The `immature_cohorts` detail lists the scan.

`auto` is a starting value from a coarse scan. It is not a measured lag curve. Set the number yourself when you know your lag. On thin data the scan can pick a cutoff that is too short; the `immature_cohorts` warning still fires then.

On the demo data loaded as custom tables (`workspace.next_dollar_custom`), `auto` resolves to `value` and 45 days, and `immature_cohorts` passes. With the old fixed values (`booked`, 0 days) it warned at 15%.

## How the gate works

- `readiness_measures` computes every measure and every threshold as columns of one row (the validation-table pattern). `readiness_report` turns that row into one row per check.
- The last statement of the file is the gate. When a hard check fails, it calls `raise_error` with every failed check and its detail. The SQL task fails, so the build job stops before `gold`. Without a failure it returns one line with the pass and warn counts.
- `readiness_report` is written before the gate statement. So it holds the result also when the gate fails.
- Two inputs come from the `mapping` task, because they need row-level work first: `unmatched_campaigns` and `readiness_tieout`.
- Thresholds are job parameters (`{{min_match_rate}}` and the others), as in every SQL file of this project.

The gate was a Lakeflow pipeline with expectations until iteration 4. It took 72 to 82 s per build, mostly pipeline start, for twelve checks on a one-row table; as SQL on the warehouse the same checks take about 10 s. The pipeline version is in git at commit `029602d` (`src/readiness/pipeline/readiness.sql`) if you want native expectations.

## Free Edition

The gate is a SQL task on the warehouse. It needs no pipeline, so the Free Edition limit of one active pipeline per type does not apply. Free Edition does allow only one active job run at a time in this workspace (measured 2026-12-11: a second run waits with "There are already 1 active runs (limit: 1)"). Two installs still run one after the other.

## The gate test

`scripts/test_gate.sh` deploys the `messy` target (the synthetic sample with seven planted defects), runs its build, and checks that the gate stops it and that the error names `booked_match_rate`, `date_coverage`, `no_negative_values` and `no_null_keys`. It then destroys the target. On 2026-12-09 it passed: the build failed at `readiness_gate`, `campaign_daily` was not created, and `readiness_report` named each defect.

| Defect | How it is planted | Check | Status | Value |
|---|---|---|---|---|
| D1 Low match rate | No seed map; the four CRM-only campaigns at four times the volume | `booked_match_rate` | fail | 0.763 |
| D2 Date gap | No input rows for day index 60 to 80 | `date_coverage` | fail | 0.883 |
| D3 Negative spend | Day index 10 of three campaigns | `no_negative_values` | fail | 3 |
| D4 NULL keys | Five booked rows with no campaign ID | `no_null_keys` | fail | 5 |
| D5 Paused campaigns | No spend after day index 120 for three campaigns | `paused_campaigns` | warn | 3 |
| D6 Lag shock | Leads from day index 100 mature half as fast | `immature_cohorts` | warn | 0.614 |
| D7 Spend with no bookings | No booked rows for two campaigns; the 16 unmapped campaigns add to it | `spend_without_bookings` | warn | 0.172 |

`time_window`, `inputs_not_empty`, `crm_tieout` and `auto_approved_mappings` pass on `messy`. `unmatched_queue` warns with 20 campaigns.
