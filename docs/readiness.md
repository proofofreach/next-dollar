# Readiness gate

The build checks your inputs before it builds the model. The checks run as a Lakeflow pipeline, `next-dollar readiness (<target>)`, in the build job task `readiness_gate`. The task sits after `mapping` and before `gold`.

A **hard** check that fails stops the build. The pipeline update fails, the task fails, and `gold` and every later task do not run. A **soft** check only warns. `readiness_report` lists every check, with its value, threshold, status and one plain sentence. It is written even when the gate fails.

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

Change a hard threshold with `--var`, for example `scripts/install.sh custom --var min_match_rate=0.70`. A lower threshold lets the build run on less of your booked outcome. Plans then ignore the rest.

## Read the report

```sql
select check_id, severity, status, value, threshold, detail
from <catalog>.<schema>.readiness_report
order by case status when 'fail' then 0 when 'warn' then 1 else 2 end, check_id;
```

`scripts/install.sh` prints the failed and warning checks when the build fails, and a count by status when it succeeds. The dashboard shows the same table ("Input checks of the last build").

On the demo every check passes except `unmatched_queue`, which warns: 4 CRM campaigns (an event, outbound, partner referrals, a customer webinar) have booked opportunities and no ad campaign. 97.9% of booked pipeline value in the mature window map to a spend campaign.

## What to do when a check fails

| Check | What to do |
|---|---|
| `inputs_not_empty` | Fix the view or table that is empty. Check its filters and dates. |
| `no_null_keys` | Fill or drop the rows with no `campaign_id` or `date` in your view. |
| `no_negative_values` | Find refunds or corrections stored as negative rows. Net them per day, or drop them. |
| `booked_match_rate` | Read `unmatched_campaigns` where `side = 'booked_no_spend'`. Map the large ones in `campaign_map`, or mark them `not_paid` if they are not paid media. See [mapping.md](mapping.md). |
| `date_coverage` | Find the missing days in `input_spend`. A connector gap or a date filter is the usual cause. |
| `time_window` | Load more history, or lower `maturity_days` if your booked outcomes arrive sooner. |
| `crm_tieout` | Compare your booked view with the CRM report. Look for a filter, a stage rule or a date rule that differs. |
| Soft checks | Read the detail. Paused campaigns and immature cohorts bias plans; spend with no bookings may need a map row. |

If you accept the risk, change the threshold variable. Do not remove the gate.

## CRM tie-out

Add one row per number you trust from a CRM report. `metric` is `booked_conversions` or `booked_value`. The gate sums the same measure over all rows of `input_booked_conversions` with `date` in the period and compares.

```sql
insert into <catalog>.<schema>.readiness_reference values
  ('booked_value', date'2026-07-01', date'2026-07-31', 41250000, 'Salesforce report: Pipeline by lead month');
```

With no reference rows the check passes with the detail "no CRM reference supplied".

## How the gate works

- Each check is a pipeline expectation (P1, [Expectations](https://docs.databricks.com/aws/en/ldp/expectations)). Hard checks use `ON VIOLATION FAIL UPDATE`. Soft checks use the default, which records the violation and goes on.
- An expectation cannot reference another table (P2). So `readiness_measures` computes every measure and threshold as columns of one row, and `readiness_gate` puts the expectations on that row: the "validation table" pattern ([Expectation patterns](https://docs.databricks.com/aws/en/ldp/expectation-patterns)).
- A validation table does not gate tables in the same pipeline (P4). So the model is not in the pipeline. The build job's `gold` task depends on the pipeline task, and a failed update fails the task ([Validation tables and pipeline control flow](https://docs.databricks.com/aws/en/ldp/expectation-patterns#validation-control-flow)).
- `readiness_report` is a separate flow with no expectation. "In a triggered pipeline, the failure of a single flow does not cause other parallel flows to fail" (P3, [Fail on invalid records](https://docs.databricks.com/aws/en/ldp/expectations#fail)). Verified on Free Edition on 2026-12-09: with a failed gate, `readiness_report` was written with the failed row, and `gold` did not run.
- The pipeline reads job parameters with named-parameter syntax (`:min_match_rate`). The build job pushes its parameters down to the pipeline task (P5, [Pipeline parameters](https://docs.databricks.com/aws/en/ldp/parameters)).
- The pipeline sets `pipelines.numUpdateRetryAttempts: 0`. Without it a failed expectation retried the update until the job was cancelled, even in development mode.
- Two inputs come from the `mapping` task, because they need row-level work first: `unmatched_campaigns` and `readiness_tieout`.

## Free Edition

Free Edition allows "one active pipeline per pipeline type" (P6, [Free Edition limitations](https://docs.databricks.com/aws/en/getting-started/free-edition-limitations)). On 2026-12-09 the `demo`, `criteo` and `messy` targets each had their own readiness pipeline in one workspace, and each ran, one at a time. So "active" means running, not existing. Run one install at a time.

The gate task adds about 60 to 80 seconds to the build, most of it pipeline start-up.

## The gate test

`scripts/test_gate.sh` deploys the `messy` target (the synthetic sample with seven planted defects), runs its build, and checks that the gate stops it. It then destroys the target. On 2026-12-09 it passed: the build failed at `readiness_gate`, `campaign_daily` was not created, and `readiness_report` named each defect.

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
