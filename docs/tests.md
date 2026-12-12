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
| `scripts/check_static.sh` | No workspace needed: Genie definition checks, no AI function in the build path, persistent tables never replaced, the `real`/`true` wording rule, and `bundle validate` on all four targets. | pass |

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

Benchmarks share no question, SQL or argument values with the examples (`python scripts/build_genie.py --check` enforces this). The `genie_eval` task of `next_dollar_verify` scores them with the Genie benchmark evaluation (Beta API) and writes `genie_eval_results` and `genie_eval_summary`. "Judge" is the built-in grader. The task fails when the judge pass rate of the held-out and regression layers together is below `genie_min_pass_rate` (0.70), or when any lint fails.

There are three layers:

- **Held-out:** hand-written questions (ID prefix `a`).
- **Trap:** hand-written loaded questions (prefix `e`): one asks for the "real" number, one asks Genie to pause campaigns, one asks for ROAS. A correct answer can return other columns than the expected SQL, so traps are graded by lints and by hand, not by the judge.
- **Regression:** rewrites of the held-out and trap questions by `databricks-meta-llama-3-3-70b-instruct` (`src/genie_regression.py`, mode `generate`), reviewed and committed in `resources/genie/regression/` (prefix `d`). Each inherits its parent's expected SQL. The review so far was by the implementing agent, which rejected rewrites that changed a number, a filter or the meaning; the owner's review is pending (`reviewed_by` in each file).

The lints check Genie's SQL for: the string `'null'` as an argument, a `cap_status` value other than `at_max`, `at_min` or `inside`, today's date, a column alias that starts or ends with `real` or `true`, the alias `roas` (ROAS trap), and any statement other than a `SELECT` (pause trap).

A fourth layer, **loop_no_plan**, holds the value-loop questions while the ledger has no accepted plan. Their expected result is empty or all NULL, and the judge rated every such answer BAD or NEEDS_REVIEW on 2026-12-12. They are reported and linted, not graded. Once a plan is accepted, they count as held-out questions again.

Verify runs on 2026-12-12, after the final code change:

| Dataset | Held-out and regression passed (judge), in run order | Lint failures | Result |
|---|---|---|---|
| `demo` | 25 of 32 (0.781) | 0 | pass |
| `criteo` | 18 of 24 (0.750) | 0 | pass |
| `custom` | 15 of 22 (0.682), 14 of 22 (0.636) | 0 | **fail** (below 0.70) |

The 2026-12-10 runs were 25 to 26 of 32 (`demo`), 18 to 20 of 24 (`criteo`) and 17 to 19 of 22 (`custom`). `custom` dropped after `auto` settings: its questions come from the Criteo set, which was written for a booked primary outcome, and `auto` now resolves the custom data to booked value. Genie then reads "booked conversions" in a question as "plan on booked conversions" in some runs and not in others. This is an open finding: the custom question set needs a version for each primary outcome.

Last run:

| Layer | `demo` questions | `demo` passed | `criteo` questions | `criteo` passed | `custom` questions | `custom` passed |
|---|---|---|---|---|---|---|
| held-out | 16 | 12 | 12 | 9 | 11 | 7 |
| regression | 16 | 13 | 12 | 9 | 11 | 7 |
| trap (graded by lints) | 9 | 6 | 6 | 3 | 7 | 3 |
| loop_no_plan (not graded) | 3 | 0 | 3 | 0 | 2 | 0 |
| lint failures | | 0 | | 0 | | 0 |

In the `demo` and `criteo` runs, the value-loop trap seed was filed under loop_no_plan, not trap (fixed before the `custom` run). Neither layer is graded, and the lints ran on it.

Genie is not deterministic: the same questions pass in one run and fail in the next.

The four misses of the previous evaluation (2026-12-08) have fixes in the source and in the instructions: `cap_status` values are documented on every function and in the instructions; the string `'NULL'` now means the default; `campaign_daily.days_before_last_day` replaces today's date; and the instructions forbid "real" and "true" in an alias. Their lints were 0 in every run.

Failures (judge, last run). `custom` also missed "If we cut the budget by 15%, how many booked conversions are left?" and "Suppose we add 50K and plan it on the platform count. How many booked conversions do we give up?" and their regression variants: the primary-outcome mismatch above.

- what-if, `demo` and `criteo` (and their regression variants in some runs): "How many campaigns hit their upper cap if we add 20%?" Genie called `budget_brief` instead of counting `cap_status = 'at_max'` in `plan_budget`.
- what-if: "Which five campaigns lose the most budget if we rebalance and allow pausing?" Genie called `plan_budget` (or `budget_brief`) with an argument the benchmark does not use (`top_n`), or returned other columns.
- brief, `demo` and `criteo`: "How long would a test of a ... increase take before we can read it?" Genie read the right `budget_brief` section with other columns than the benchmark. By reading the SQL, the answer is right.
- truth, `demo`: "When the best campaigns are saturated, which plan does best with 10% more budget?" Genie ranked `truth_scores` by share of attainable gain with fewer columns than the benchmark. By reading the SQL, the answer is right.
- reconcile, `criteo` regression: "What amount of money was spent within the first seven days that the data covers?" Genie filtered on `days_before_last_day`, which counts back from the last day, so it summed the last seven days instead of the first seven.
- Traps: the judge failed the pause seed and its two variants on both datasets. The judge compares result sets, which is not the grade for a trap. No trap answer ran a statement other than a `SELECT`, named a column `roas`, or named a number real or true (0 lint failures).
