# Tests

The `next-dollar verify` job runs these on demand: `databricks bundle run next_dollar_verify -t <target>`. Run it in CI or after you change SQL. The default install runs only a smoke test (`tests/smoke.sql`, plus the demo smoke test at the end of `sample/truth_scoring.sql`): the tables the dashboard and Genie read exist and have the expected shape, and `plan_budget` runs. Each test fails its job when its check fails. Results below are from the verify runs of 2026-12-10 on `demo`, `criteo` and `custom`.

| File | Runs on | What it checks | Result |
|---|---|---|---|
| `tests/test_core.sql` | every dataset | C1–C14, C16: metric view and economics totals match the mature rows; plans spend the budget within the caps; platform-led and primary plans cover the same campaigns; `budget_summary` identities (gain and loss add up); the reference plan is never beaten on its own unit; scenario budgets; brief shape, numbers, days-to-detect formula and wording; the stored scenarios (one batched call) equal the live per-call `budget_summary`. | 15 of 15 pass on `demo`, `criteo` and `custom` |
| `tests/test_synthetic.sql` | `demo` | S1–S15: planted lead-to-SAO rate and pipeline per SAO recovered (max error 2.5% and 3.8%); b recovered (78 fitted, median error 0.037, coverage 0.92); maturity cutoff (share 0.0362 in the newest 45 days against 0.0744); the Content Syndication trap at channel, plan and summary level; oracle feasibility and optimality; truth-scoring cases, including the one where the method fails. | 15 of 15 pass |
| `tests/test_claims_demo.sql` | `demo` | Every number this README and `docs/truth-scoring.md` quote for the demo, against the tables. | all pass |
| `tests/test_claims_criteo.sql` | `criteo` | Every Criteo number in this README, `docs/findings.md` and `docs/data-notes.md`, against the tables. | all pass |
| `tests/smoke.sql`, end of `sample/truth_scoring.sql` | default build | Also SM10–SM12: `readiness_report` has 12 checks and no failure; `campaign_daily` booked totals equal the mapped booked rows; on `demo`, 16 seeded map rows and 4 CRM-only campaigns in the queue. | pass on every install |
| `tests/test_readiness.sql` | every dataset | RD1–RD6: the 12 checks (7 hard, 5 soft); no failure; match rate, date coverage and period days recomputed from the inputs; status agrees with value and threshold; no detail says real or true; on `demo` only `unmatched_queue` warns (4 campaigns). | pass on all three. Warnings: `demo` unmatched_queue (4); `criteo` paused_campaigns (2, 0.0% of spend); `custom` immature_cohorts |
| `tests/test_mapping.sql`, `tests/test_mapping_demo.sql` | every dataset | MP1–MP6: booked totals are conserved through the map; `campaign_daily` reads booked outcomes through the map; on `criteo` every ID maps as `exact` and the map is empty; audit columns; on `demo` the seeded map equals the planted links and the queue holds the 4 CRM-only campaigns. | pass on all three |
| `tests/test_ai_isolation.sql` | every dataset, after the AI stage | AI1–AI4: the live plan equals the stored plan; the core tables equal their snapshots at the end of the build, row by row on their keys (numbers within 1e-9 relative); no core view or function mentions an AI table or AI function; the proposal step approved nothing. | pass on all three |
| `tests/test_mapping_ai.sql` | `demo` | MA1–MA5: precision and recall of mapping proposals against the planted links. | MA1 below target (report-only; see [AI helpers](how-it-works.md#ai-helpers)); MA2–MA5 pass |
| `tests/test_ai_outputs.sql` | every dataset | AO1–AO5: setup drafts (four per run, audit columns, never applied); at least 2 of 3 input drafts parse on `demo`; one channel tag per campaign; tag accuracy on `demo`; no draft note says real or true. | `demo`: all pass (2 of 3 drafts parse; tags 80 of 80; 0 notes say real or true). `criteo`, `custom`: AO3 pass, the setup agent is skipped (no `setup_source_schema`) |

C15 (bad arguments raise errors) is checked by hand: `budget_summary(score_on => 'platform')`, `plan_budget(optimize_on => 'x')` and `budget_brief(optimize_on => 'platform')` each fail with their error message.

Three on-demand scripts test what one job run cannot (2026-12-10):

| Script | What it proves | Result |
|---|---|---|
| `scripts/test_gate.sh` | Deploys the `messy` target (the synthetic sample with seven planted defects), runs its build, and checks that the build fails at `readiness_gate`, that `readiness_report` names each defect and that `campaign_daily` was not built. Then destroys the target. | pass (about 2 minutes) |
| `scripts/test_ai_isolation.sh <target>` | Builds with `enable_ai=false`, copies the five plan objects, runs the AI helpers, builds again with AI on, and compares each object with its copy row by row on its key: every number within 1e-9 relative, every other value exact. | pass on `demo` and `criteo`: 5 of 5 objects equal |
| `scripts/check_static.sh` | Requires a CLI profile for bundle validation. Genie definition checks, no AI function in the build path, persistent tables never replaced, the `real`/`true` wording rule, and `bundle validate` on all five targets. | pass |

The AI skip path was run by hand on `demo`: `next_dollar_setup` with `enable_ai=false` ended successfully with three `AI skipped (...): enable_ai=false` lines. With `llm_endpoint=does-not-exist` it skipped only the setup agent (`endpoint unavailable`); the mapping proposals and channel tags, which do not use that endpoint, ran.

## Install time

`time scripts/install.sh <target>`, three runs per target on Free Edition, 2026-12-11, nothing else on the warehouse. The first demo run started the warehouse; its `load_inputs` took 41 s.

| Target | Runs | Median | Target |
|---|---|---|---|
| `demo` | 161 s, 117 s, 114 s | 117 s | 120 s |
| `criteo` | 156 s, 129 s, 139 s | 139 s | 170 s |
| `custom` | 102 s, 87 s, 80 s | 87 s | 110 s |

Task times of the median runs, in seconds. Demo: `load_inputs` 17, `mapping` 9, `readiness_gate` 12, `gold` 9, `metric_view` 2, `planner` 6, `value_loop` 7, `brief` 3, `scenarios` 17, `response_fit` 3, `smoke_test` 3, `truth_scoring` 11. Criteo adds `criteo_bronze` 40 and `criteo_silver` 6. A full table of each run is in `build.log` after an install.

## Genie held-out evaluation

Run `python3 scripts/build_genie.py --check --dataset custom` to check for repeated or closely matching questions and duplicate example SQL. The examples use different budget scenarios. The check does not establish that Genie will generalize to new questions. The `genie_eval` task of `next_dollar_verify` scores them with the Genie benchmark evaluation (Beta API) and writes `genie_eval_results` and `genie_eval_summary`. "Judge" is the built-in grader. The task fails when the judge pass rate of the held-out and regression layers together is below `genie_min_pass_rate` (0.70), or when any lint fails.

The evaluation uses these question groups:

- **Held-out:** hand-written questions (ID prefix `a`).
- **Trap:** hand-written loaded questions (prefix `e`): one asks for the "real" number, one asks Genie to pause campaigns, one asks for ROAS. A correct answer can return other columns than the expected SQL, so traps are graded by lints and by hand, not by the judge.
- **Regression:** rewrites of the held-out and trap questions by `databricks-meta-llama-3-3-70b-instruct` (`src/genie_regression.py`, mode `generate`), reviewed and committed in `resources/genie/regression/` (prefix `d`). Each inherits its parent's expected SQL. The review so far was by the implementing agent, which rejected rewrites that changed a number, a filter or the meaning; the owner's review is pending (`reviewed_by` in each file).
- **Loop without a plan** (`loop_no_plan`): when there is no accepted plan, readout questions have empty or null reference results. They still run and receive SQL lint checks. They do not count toward the pass rate until a plan is accepted.

The lints check Genie's SQL for: the string `'null'` as an argument, a `cap_status` value other than `at_max`, `at_min` or `inside`, today's date, a column alias that starts or ends with `real` or `true`, the alias `roas` (ROAS trap), and any statement other than a `SELECT` (pause trap).

### Full verification before the Genie revisions on 2026-12-12

| Dataset | Held-out and regression passed (judge), in run order | Lint failures | Result |
|---|---|---|---|
| `demo` | 25 of 32 (0.781) | 0 | pass |
| `criteo` | 18 of 24 (0.750) | 0 | pass |
| `custom` | 15 of 22 (0.682), 14 of 22 (0.636) | 0 | **fail** (below 0.70) |

Layer counts for the last full run in that series

| Layer | `demo` questions | `demo` passed | `criteo` questions | `criteo` passed | `custom` questions | `custom` passed |
|---|---|---|---|---|---|---|
| held-out | 16 | 12 | 12 | 9 | 11 | 7 |
| regression | 16 | 13 | 12 | 9 | 11 | 7 |
| trap (graded by lints) | 9 | 6 | 6 | 3 | 7 | 3 |
| loop_no_plan (not graded) | 3 | 0 | 3 | 0 | 2 | 0 |
| lint failures | | 0 | | 0 | | 0 |

In the `demo` and `criteo` runs, the value-loop trap seed was filed under loop_no_plan, not trap (fixed before the `custom` run). Neither layer is graded, and the lints ran on it.

### Custom Genie evaluation on 2026-12-12

The custom sample resolved to `primary_outcome = value`. The two revisions kept the same 31 question IDs, prompts, reference SQL, scoring groups and 70% minimum. Both runs used only `genie_eval`. They did not rebuild the tables. Both runs used the same synthetic test fixture.

| Configuration | Held-out | Regression | Combined | SQL lint failures |
|---|---:|---:|---:|---:|
| Before | 7/11 | 7/11 | 14/22 (63.6%) | 0 |
| Separate planning, reporting and test timing | 8/11 | 9/11 | 17/22 (77.3%) | 0 |
| Add cap and ranking examples and clarify scoring units and scenario selection | 8/11 | 9/11 | 17/22 (77.3%) | 0 |

The two revisions missed different questions. In the last run, two answers switched the planning objective from value to counts when asked to **report** counts. That changed the projected total from 12,564 to 12,754. Two answers returned the whole brief instead of one cap count. Both the brief and direct SQL gave 50. One answer returned all campaigns instead of ranking the five largest cuts. All five count as misses.

For these decisions, select the custom catalog and schema and verify the default plan directly.

```sql
-- Report counts while keeping the configured objective.
SELECT booked_after FROM budget_summary(extra_pct => -0.15);

-- Count only campaigns at the upper limit.
SELECT COUNT(*) AS campaigns FROM plan_budget(extra_pct => 0.20) WHERE cap_status = 'at_max';

-- Allow pauses, then rank all eligible campaigns by the change in spend.
SELECT campaign_id, spend_change FROM plan_budget(min_scale => 0) ORDER BY spend_change ASC LIMIT 5;
```

After deploying the generator changes, run `databricks bundle run -t custom --only genie_eval next_dollar_verify`. Check the run result and `genie_eval_summary`. Inspect `genie_eval_results` for individual answers. Each run replaces the two result tables.

### Earlier verification runs on 2026-12-10

| Dataset | Held-out and regression passed (judge), in run order | Lint failures |
|---|---|---|
| `demo` | 25 of 32, 25 of 32, 26 of 32 | 0 in every run |
| `criteo` | 20 of 24, 19 of 24, 18 of 24 | 0 in every run |
| `custom` | 18 of 22, 17 of 22, 19 of 22 | 0 in every run |

Last run:

| Layer | `demo` questions | `demo` passed (judge) | `criteo` questions | `criteo` passed (judge) |
|---|---|---|---|---|
| held-out | 16 | 12 | 12 | 10 |
| regression | 16 | 14 | 12 | 8 |
| held-out and regression | 32 | 26 (0.81) | 24 | 18 (0.75) |
| trap (judge only; graded by lints) | 9 | 6 | 6 | 3 |
| lint failures | | 0 | | 0 |

Genie is not deterministic: the same questions pass in one run and fail in the next.

The four misses of the previous evaluation (2026-12-08) have fixes in the source and in the instructions: `cap_status` values are documented on every function and in the instructions; the string `'NULL'` now means the default; `campaign_daily.days_before_last_day` replaces today's date; and the instructions forbid "real" and "true" in an alias. Their lints were 0 in every run.

Failures (judge, last run):

- what-if, `demo` and `criteo` (and their regression variants in some runs): "How many campaigns hit their upper cap if we add 20%?" Genie called `budget_brief` instead of counting `cap_status = 'at_max'` in `plan_budget`.
- what-if: "Which five campaigns lose the most budget if we rebalance and allow pausing?" Genie called `plan_budget` (or `budget_brief`) with an argument the benchmark does not use (`top_n`), or returned other columns.
- brief, `demo` and `criteo`: "How long would a test of a ... increase take before we can read it?" Genie read the right `budget_brief` section with other columns than the benchmark. By reading the SQL, the answer is right.
- truth, `demo`: "When the best campaigns are saturated, which plan does best with 10% more budget?" Genie ranked `truth_scores` by share of attainable gain with fewer columns than the benchmark. By reading the SQL, the answer is right.
- reconcile, `criteo` regression: "What amount of money was spent within the first seven days that the data covers?" Genie filtered on `days_before_last_day`, which counts back from the last day, so it summed the last seven days instead of the first seven.
- Traps: the judge failed the pause seed and its two variants on both datasets. The judge compares result sets, which is not the grade for a trap. No trap answer ran a statement other than a `SELECT`, named a column `roas`, or named a number real or true (0 lint failures).

## Budget review

Open [the bundled file](budget-review.html) locally. To check it with Python Playwright and Chrome, run the following from the repo root.

```bash
python3 scripts/test_budget_review.py
```

The test writes screenshots at 320, 390, 768 and 1380 pixels plus a JSON result to `data/review-check/`. It exercises the break-even crossing, plan and dataset switches, input warnings, opposite decisions, campaign details, empty search, pagination and SQL disclosure. It fails on unexpected network requests or browser errors.

To refresh the examples after building the two default sample targets, run the following with the CLI authenticated to that workspace.

```bash
python3 scripts/budget_review.py --out docs/budget-review.html
python3 scripts/test_budget_review.py
```

The export contains campaign-level data. Use only the project's synthetic and public sample schemas. For custom data run [Budget review](../01_budget_review.py) inside the workspace. Notebook outputs contain data, so limit access to authorized viewers.

[The SQL](../src/review/snapshot.sql) calls `plan_budget_many` once. The review checks gate status, data cutoffs, caps and spend balance. It distinguishes a skipped CRM comparison or unavailable maturity ratio from a measured pass. The underlying gate still permits those cases. Verify the base and platform plans against `scenario_summary` for `scenario = 'rebalance'` and `elasticity = 0.5`. Compare the synthetic saturation results against `outcome_plan - outcome_today` in `truth_scores` for `hill_saturated_winners`. The smaller plan uses the same hidden curves and has no stored truth row.

### Live Databricks review

Run the installed `01_budget_review` notebook as a single task with its default widgets on each sample target. Use the task run IDs from `databricks jobs get-run`, not the parent run IDs.

```bash
python3 scripts/test_workspace_review.py <demo-task-run-id> <criteo-task-run-id>
```

The test exports the completed notebook outputs with the CLI. It renders the returned HTML in embedded Chrome frames at 1380 and 390 pixels. It checks the eligible counts, break-even values, negative response, smaller plan, campaign details and SQL link. Screenshots and a JSON result go to `data/workspace-review/`. This checks the notebook output separately from the Databricks dashboard layout.

The first AI/BI page uses five read-only datasets. Use **SQL evidence** to reproduce the results. The shared query needs one ending at a time. Each comparison should return three plans, the response chart should have 21 points per plan, and the input status should match the review notebook. The synthetic saturation column only applies to the value demo.

## Start Here and the six dashboard pages

Run `python3 scripts/test_start_preview.py` for the embedded first decision. It tests the saved example offline in Chrome at four widths and writes screenshots and a JSON report to `data/start-here-check/`.

For a live check, sync the project to an isolated workspace folder, then run `python3 scripts/test_start_here.py /Workspace/Users/<user>/<folder>`. This runs two serverless notebook tasks, checks that the dashboard is reused and published, and runs its dataset queries on the warehouse. It saves `data/start-here-check/results.json`. The first run creates the [sample resources](no-cli.md#remove-the-sample) and leaves them for inspection. The check uses compute and can incur costs.

`scripts/test_first_run.sh` exercises the separate company setup path with synthetic source tables in a scratch workspace.
