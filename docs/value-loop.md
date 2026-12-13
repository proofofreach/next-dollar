# Value loop

**The question:** did last month's move work? **The answer the product can give:** how booked conversions responded to the spend change, compared with what the plan predicted, with an interval, or the words "not enough power".

## How it works

1. **Accept a plan.** Step 6 of the Company setup notebook stores the plan in `plan_ledger` (one row: when, by whom, who decided, the arguments and the baseline) and `plan_ledger_lines` (one row per campaign). `accepted_by` is `current_user()`. Both tables are persistent: a rebuild keeps them, and `bundle destroy -t custom` keeps them.
2. **Stage the move.** With **stage half as a test** (the default), the campaigns the plan moves (planned scale at least 5% away from 1) are split into two halves within raises and within cuts: `move_now` and `hold`. The split alternates in the order of `xxhash64(plan_id, campaign_id)`, so nobody picks the halves, and the halves differ by at most one campaign per direction. The team moves the first half now. The second half is the comparison. This balances campaign counts. Raises and cuts can differ in size. Check the staged daily net change in step 6, even for a fixed budget.
3. **Apply it.** `plan_to_execute` lists each campaign of the newest accepted plan with its current and its new daily spend and its arm.
4. **Read it.** Every build recomputes `plan_readout_lines`, `plan_readout` (tables) and `response_evidence` (a view) from the current `campaign_daily`, in the `value_loop` task. Accepting or cancelling a plan recomputes them too. If your CRM restates old data, an old readout moves.

Without the split there is no fair comparison: the plan raises campaigns because they looked good, and campaigns that looked good tend to look worse later for no reason at all (regression to the mean).

Cancel a plan with `src/loop/16_cancel.sql` (parameter `plan_id`). It is the only update of `plan_ledger`: it sets `status`, `cancelled_by` and `cancelled_at`. A cancelled plan drops out of `plan_to_execute` and the readout.

## The estimator

Per accepted plan: B is the baseline window stored at acceptance (the mature window of that build). E is the evaluation window: `eval_days` (28) days from `effective_from`. For campaign i: s0 and n0 are spend per day and booked conversions in B; s1 and n1 the same in E.

- Δs = ln(s1 / s0). Δy = ln((n1 / days_E) / (n0 / days_B)). z = ln(target scale) for `move_now`, 0 for `hold`.
- Rows: campaigns in the two halves with n0 ≥ 30 and n1 ≥ 5. Weight w = 1 / (1/n0 + 1/n1).
- Δs, Δy and z are demeaned within each direction (raise, cut), with the weights.
- **Measured exponent:** b = Σ w·z·Δy / Σ w·z·Δs. The assignment is the instrument, so a team that follows the plan only in part does not bias b.
- **Compliance:** Σ w·z·Δs / Σ w·z². 1.0 means the moves were made as planned.
- **Standard error:** e = Δy − b·Δs; σ² = max(1, Σ w·e² / (n − 3)); se = sqrt(σ² · Σ w·z²) / |Σ w·z·Δs|. The floor of 1 means the interval is never narrower than count noise allows. Interval: b ± t(n − 3) · se, with t from a table for up to 30 degrees of freedom and 1.96 above.
- The estimator runs on booked conversions, not on booked value. Deal sizes have a long tail. Value is shown as conversions times the baseline value per conversion, and the text says so.

The estimator is the table function `readout_estimate` (`src/loop/10_loop.sql`). `plan_readout` calls it on `plan_readout_lines`; the test `src/tests/test_loop.sql` calls it on hand-made rows.

**Status, in this order:**

| Status | Rule | What the user reads |
|---|---|---|
| `waiting` | E has not ended, or its booked outcomes are not mature (E end after `run_settings.mature_through`) | "Readable on <date>." |
| `not_executed` | compliance < 0.5 | "Less than half of the planned change was made. Nothing to read." |
| `not_enough_data` | fewer than 8 rows, or a half is empty in a direction | "Too few campaigns to compare." |
| `not_enough_power` | t · se > 0.25 | "The test cannot tell a weak response from a strong one. This is not 'no effect'." |
| `read` | otherwise | Verdict: `below_range` if the interval is under 0.3; `above_range` if it is over 0.7; else `within_range`. |

**Predicted against measured, for the `move_now` half:** the hold half gives the growth per direction, G = (Σ n1 / days_E) / (Σ n0 / days_B). Expected without the move: base = n0 / days_B · G · days_E. Predicted change = Σ base · (exp(0.5 · Δs) − 1), with the range at b = 0.3 and 0.7. Measured change = the same sum at the measured b, with the range at the ends of its interval. The plain difference Σ (n1 − base) is shown with no interval.

**Two weaker reads, labeled as such:**

- **Early read** (`early_platform`): the same estimator on platform conversions, as soon as E ends. Label: "Early signal on the platform count. Decide on the booked outcome."
- **Observational read** (`observational`): for a plan accepted with no holdout. All moved campaigns, demeaned within channel. Label: "Observational. The plan chose these campaigns, so this is not a test. Campaigns that looked good tend to fall back." It never returns a verdict.

**Evidence adds up.** `response_evidence` pools the `read` results of type `booked` of all plans, weighted by 1/se². This is what cycle N has that cycle N−1 did not.

## What the loop can and cannot claim

It can claim:

- "The plan of <date>, accepted by <person>, predicted +X booked conversions for the half that moved. Booked conversions changed by +Y (range L to U), compared with the half that was held."
- "The response exponent measured so far is b (range). The plan assumed 0.5."
- "This test cannot tell", when that is the case.

It cannot claim:

- **Incrementality.** Booked outcomes are the advertiser's own attribution. A retargeting campaign can collect more credit when it spends more and add nothing. Only a holdout on total outcomes shows incrementality. Every surface says this: the `claim_scope` column, the brief, the dashboard and the Genie instructions.
- Anything about one campaign.
- Anything from a plan with no holdout, beyond a description.
- Effects that cross campaigns. Campaigns that share an audience affect each other; the split does not remove this.
- Anything before E has matured. With `eval_days` 28 and `maturity_days` 45, the first read comes 73 days after the move.
- A budget gain. One read is one read.
- Much at low volume. See the simulation below.

## Where it shows

- **Dashboard:** the page "Test results": the plans (accepted at, by, decided by, budget change, status, readable on), predicted against measured change with ranges, the measured b beside the assumed 0.5, the two halves, and the `claim_scope` sentence. With no plan: "No plan accepted yet. Accept one in the Company setup notebook."
- **Brief:** the last section of `budget_brief`, `Last move`: the newest accepted plan, its status, predicted against measured, and the `claim_scope` sentence.
- **Genie:** `plan_ledger`, `plan_readout` and `response_evidence` are attached. Genie answers "did the move work" from `plan_readout` and always returns the status and the interval.

## Tests

- `src/tests/test_loop.sql` (verify job, every dataset): LP1 checks b, se and compliance of a hand-made case of 12 campaigns against a hand computation within 1e-9; LP2 checks each status rule; LP3 and LP4 check that only status `read` has a verdict and that the text passes the wording rule.
- `src/tests/smoke.sql` SM13 (every install): `plan_readout`, `plan_readout_lines` and `response_evidence` exist and run, also with an empty ledger.
- `scripts/test_loop.sh` (on demand): the integration test of the shipped SQL on synthetic data (below).

## Simulation

### Integration test of the shipped SQL

`scripts/test_loop.sh` deploys the `loop` target (synthetic sample, schema `next_dollar_loop`), builds it, accepts a rebalance with a holdout through `src/loop/15_accept.sql`, and executes the plan in the generator (`sample_plan_execution`). It builds again with 253 days of data, so the evaluation window has matured, once with the planted response (`sample_defects = loop`) and once with none (`loop_flat`). Then it destroys the target. On 2026-12-11 it passed in 7 min 42 s:

| Build | Read | Status | Compliance | Measured b | se | Verdict |
|---|---|---|---|---|---|---|
| `loop` (planted response) | booked | read | 0.957 | 0.553 | 0.106 | within_range |
| `loop` | early_platform | read | 0.958 | 0.588 | 0.034 | within_range |
| `loop_flat` (no response) | booked | read | 0.956 | 0.002 | 0.103 | below_range |
| `loop_flat` | early_platform | read | 0.958 | 0.038 | 0.025 | below_range |

36 campaigns moved now, 37 were held and 5 were unchanged. b* (the reader's formula on the planted exponents) was 0.535, within 3 se of the measured 0.553. On one plan at the demo's volume the interval was ±0.21.

### Calibration and the multi-cycle loop

`src/sim/loop_simulation.py` (job `next_dollar_simulate`, demo target, on demand) runs 200 seeds of 4 cycles of 28 days in five worlds: the four hidden-curve worlds of truth scoring and `flat` (no response), at the demo's volume (about 35 booked conversions per campaign per 28 days) and at one tenth. Booked conversions are Poisson around the hidden curve; deal sizes are lognormal with σ = 1; each cycle has a common factor (lognormal, σ = 0.10) and each campaign a drift (normal, σ = 0.10). The baseline is observed with the same noise, so regression to the mean is present. Arms: (a) hold today's budget; (b) the shipped plan (b = 0.5), applied in full each cycle; (c) the loop: the staged plan, the reader, and the next plan with the measured b per channel, shrunk toward 0.5 (prior sd 0.15) and clipped to 0.1 to 0.9; (d) the oracle, which knows the hidden curves. Its planner and reader are tied to the shipped SQL: the reader equals `plan_readout` on the data of the integration test within 1e-6, and the planner equals `rebalance_plan` within 0.5% of spend per campaign; the notebook fails otherwise. Every reader test is one cycle's read: 800 per world and volume. The run took 48 s.

The thresholds were fixed before the first run.

| # | Condition | Kind | Measured (2026-12-11) | Result |
|---|---|---|---|---|
| S1 | In `flat`, the interval leaves out 0 in at most 8% of tests | Hard | 4.8% (demo volume); 3.3% (one tenth, 30 tests with an interval) | pass |
| S2 | The interval covers b* in at least 90% of tests, per world, at demo volume | Hard | 95.1% to 96.1% | pass |
| S3 | Saturated winners, demo volume: after 4 cycles the loop is at or above hold in at least 90% of seeds, and its median beats the shipped plan | Decides C6 | Loop at or above hold in 0% of seeds (median −1.28% against hold); shipped −1.77% | fail |
| S4 | The three other worlds, demo volume: the loop's median gain is at least 80% of the shipped plan's | Decides C6 | 74% (`power_b05`: 5.62% / 7.56%), 76% (`power_mixed_b`: 7.01% / 9.19%), 74% (`hill_random`: 3.94% / 5.33%) | fail |
| S5 | One-tenth volume: in every world the loop's median is no more than 0.5% below hold | Reported | Saturated winners −2.07% (the others 0% to +4.47%); 96% of tests have too few rows, 4% lack power, none reads | fail |

Reader detail at demo volume: 22% to 27% of tests end as `read`, 73% to 78% as `not_enough_power`. The median half-width of the interval is 0.33 to 0.39. Over four cycles the half-width is wider than on the first plan (±0.21 above), because later plans move less and their baselines are 28 days, not the full mature window.

**What this means.** The reader is calibrated: its intervals cover the planted response and rarely call a flat world responsive (S1, S2). The loop does not repair the case where the method loses money: with the best campaigns the most saturated, it loses less than the shipped plan, but it still loses against holding the budget in every seed (S3). In the other worlds, staging half the moves gives up about a quarter of the shipped plan's gain (S4). So **the loop measures; it does not improve the plan.** Feeding the measured b back into the planner (task C6) was not built.

**Volume floor.** At one tenth of the demo's volume (about 3.5 booked conversions per campaign per 28 days) no test was readable: 96% had too few campaigns with at least 5 booked conversions in the evaluation window. Use the loop when most moved campaigns book at least 30 conversions in the baseline and 5 in each 28-day window.

## Personal data

`plan_ledger.accepted_by` and `cancelled_by` hold workspace logins; `decided_by` is free text; `campaign_map.approved_by` and `install_state.created_by` hold logins. All stay in your own schema. Nothing leaves the workspace. To remove a person's login, update those columns in your schema, for example `update plan_ledger set accepted_by = '(removed)' where accepted_by = '<login>'`. This is a manual step for the schema owner; no file in this project runs it.
