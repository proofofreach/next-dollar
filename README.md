# Next Dollar: Budget Decisions on Databricks

[![Built on Databricks](https://img.shields.io/badge/Built_on-Databricks-FF3621?style=for-the-badge&logo=databricks)](https://databricks.com)
[![Unity Catalog](https://img.shields.io/badge/Unity_Catalog-Enabled-00A1C9?style=for-the-badge)](https://docs.databricks.com/en/data-governance/unity-catalog/index.html)
[![Serverless](https://img.shields.io/badge/Serverless-Compute-00C851?style=for-the-badge)](https://docs.databricks.com/en/compute/serverless.html)
[![Free Edition](https://img.shields.io/badge/Runs_on-Free_Edition-6E40C9?style=for-the-badge)](https://www.databricks.com/learn/free-edition)

## What It Does

Next Dollar reconciles what your ad platforms report with what your own books show, then answers the question a marketing leader asks every month: **where should the next dollar go?** Ask a Genie agent in plain English. Budget what-ifs ("add 10% and let the best campaigns double") run a governed planning function live. The same function returns a decision brief a marketing leader can forward.

It is a decision layer, not a measurement model. It does not replace marketing mix modeling (Meridian, Robyn, PyMC-Marketing) or incrementality tests; it puts their output to work.

**The demo story:** a B2B company runs 80 campaigns in Paid Search, LinkedIn, Content Syndication, Review Sites and Webinars. In the mature 135 days the platforms report 176,906 leads. The books show 13,168 sales-accepted opportunities and $487.5M of pipeline. Content Syndication has the cheapest leads ($58.52 each) and the least pipeline per dollar ($7.43, against $16.83 to $40.76 for the other channels). You ask Genie where the next 10% of budget should go, what that plan would look like if you trusted lead counts, and for a brief you can forward. The data is synthetic and the trap is planted.

<!-- Screenshot: add docs/screenshots/dashboard.png and docs/screenshots/genie.png -->

## Why It Matters

- **Platform counts and your books rank campaigns differently.** The gap differs by campaign and channel. In B2B the gap can be large: cheap leads are not cheap pipeline.
- **Which count you plan on matters more than the curve.** The planner assumes one diminishing-returns curve for every campaign. With that assumption it ranks campaigns by average outcome per dollar on your books' numbers, and caps decide how far money moves. It is a cap-bounded ranking, not a measured response model.
- **Answers need to be governed.** Definitions of "conversion" live in a metric view, and budget logic lives in Unity Catalog functions, so the dashboard, Genie and SQL users get the same numbers.

The accelerator ships synthetic data with planted answers. It makes no ROI claim. Plans are scored against the planted curves, including cases where the method fails (see [Truth scoring](#tests-and-truth-scoring)). The Criteo case study in [docs/findings.md](docs/findings.md) runs the same pipeline on public data.

## Key Capabilities

- **Reconciliation metric view:** booked share, cost per platform conversion and per booked conversion, booked value and value per dollar, at any grain (campaign, channel, day, week, month).
- **What-if planner:** `plan_budget(...)` returns a plan per campaign. `budget_summary(...)` returns one row: the gain, where it comes from, and the shortfall against the same budget planned on your books' numbers. Both take any budget change, caps, curve assumption and objective (booked conversions, booked value or the platform count).
- **Decision brief:** `budget_brief(...)` returns the largest moves, the gain range across curve assumptions, the campaigns pinned by caps, the caveats and a holdout test with rough days to detect.
- **Genie agent:** sample questions, worked examples and a held-out benchmark set that shares no question with the examples. Current score: 11 of 16 on `demo` and 10 of 12 on `criteo` by the built-in judge (13 and 11 by hand). Failures are listed under [Tests](#tests-and-truth-scoring).
- **AI/BI dashboard:** reconciliation by channel, the ranking swing, the plan for the next 10% under three curve assumptions, the decision brief, and (demo) the truth-scoring result.
- **Response-curve check:** fits each campaign's diminishing-returns exponent from daily spend changes, with an interval and a reason when the fit is not usable.
- **Truth scoring:** on the synthetic data, plans are scored against planted response curves that the planner cannot see. The table under Tests reports the share of attainable gain per case, including a case where the method loses money.

### Databricks terms used here

| Term | What it is here |
|---|---|
| **Unity Catalog** | Holds the input tables, model tables, metric view and functions, with permissions and lineage. |
| **Metric view** | `reconciliation_metrics`: governed measures for platform vs booked conversions. |
| **SQL table functions** | `plan_budget`, `budget_summary` and `budget_brief`: the planner and the decision brief, callable from SQL, dashboards and Genie. `plan_budget_many` and `budget_summary_many` are the batched engine behind them: they plan many argument sets in one query. |
| **Genie agent** (formerly Genie space) | Natural-language questions over the tables, metric view and functions. |
| **AI/BI dashboard** | The one-page view of reconciliation and the budget plan. |
| **Jobs** | `next-dollar build`: loads inputs, builds the model and runs a smoke test, as SQL file tasks on the SQL warehouse. `next-dollar verify`: the full test and claims suite on serverless compute, on demand. |
| **Bundle** | `databricks.yml` and `resources/`: creates all of the above. |

## Install in Your Workspace

### What you need

| | |
|---|---|
| **Workspace** | Any cloud, including [Free Edition](https://www.databricks.com/learn/free-edition), with Unity Catalog and serverless compute. |
| **Permissions** | `USE CATALOG` and `CREATE SCHEMA` on the target catalog, and permission to create jobs, dashboards and Genie agents. |
| **On your machine** | [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) v1.30 or later, and git. |

### Quick start

```bash
git clone https://github.com/proofofreach/next-dollar.git && cd next-dollar
databricks auth login --host https://<your-workspace-url>
scripts/install.sh demo
```

The script deploys the bundle, runs the build job (synthetic data, model, planning functions, stored scenarios and brief, truth scoring, smoke test), and deploys again to create the Genie agent, which needs its tables to exist first. It takes 1.5 to 2.5 minutes and prints the links (measured on Free Edition with the Serverless Starter Warehouse, 2026-12-09: 93 s for `demo`, 135 s for `criteo`, 75 s for `custom` on 80 campaigns). The sample data is under 2 MB.

The build runs as SQL file tasks on your SQL warehouse, in one chain. The full test and claims suite is a separate job: `databricks bundle run next_dollar_verify -t demo` (about 4 minutes on serverless notebook compute). Run it in CI or after you change SQL.

### What gets created

| Resource | Name (demo target) | Notes |
|---|---|---|
| Schema | `workspace.next_dollar_demo` | Input tables, model tables, metric view, functions, scenarios, the stored brief, tests' ground truth, truth-scoring tables. |
| Job | `next-dollar build (demo)` | SQL file tasks on the SQL warehouse, one per SQL file: `load_inputs`, `gold`, `metric_view`, `planner`, `brief`, `scenarios`, `response_fit`, `smoke_test`, and on `demo` `truth_scoring` and `smoke_test_truth`. |
| Job | `next-dollar verify (demo)` | The full test and claims suite. Run it on demand; see [Tests](#tests). |
| AI/BI dashboard | `Where should the next dollar go? (demo)` | Runs on your SQL warehouse. |
| Genie agent | `Next dollar: budget questions (demo)` | Tables, metric view and the three functions attached. |

### Configuration

Set these in `databricks.yml` or pass `--var name=value` to `scripts/install.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `catalog` | `workspace` | Catalog for everything. |
| `schema` | `next_dollar_demo` | Schema for everything. |
| `dataset` | `demo` | `demo` (synthetic), `criteo` (case study) or `custom` (your own input tables). Set by the target (`-t demo`, `-t criteo`, `-t custom`), which also picks the load task. |
| `primary_outcome` | `value` (`booked` on `criteo`) | What plans optimize and score on by default: `value` (booked value) or `booked` (booked conversions). |
| `maturity_days` | `45` (`0` on `criteo`) | Newest days left out of economics and plans, because booked outcomes are not complete yet. |
| `platform_label` | `leads` | Word for the platform count in brief text. |
| `booked_label` | `sales-accepted opportunities` | Word for the booked count in brief text. |
| `value_label` | `pipeline dollars` | Word for booked value in brief text. |
| `warehouse_id` | looks up "Serverless Starter Warehouse" | SQL warehouse for the build job, the dashboard and the Genie agent. |

The `custom` target sets `primary_outcome=booked`. Set `primary_outcome=value` if your booked table has `value`.

The Genie agent definition names tables by catalog and schema. If you change either, regenerate it. The dashboard is generated per dataset:

```bash
python scripts/build_genie.py --catalog <catalog> --schema <schema> --dataset custom > resources/genie/<target>.geniespace.json
python scripts/build_dashboard.py --dataset custom > resources/dashboards/<target>.lvdash.json
```

### Use your own data

The synthetic B2B data is only the default demo. Your own data does not need it, and the `custom` target does not load it (or the Criteo data).

1. Create the schema (default `workspace.next_dollar_custom`; change it with `--var schema=<name>`).
2. In it, create three tables or views: `input_spend`, `input_platform_conversions` and `input_booked_conversions`, one row per campaign per day. The columns, rules and an example mapping from Google Ads and Salesforce are in [docs/input-contract.md](docs/input-contract.md).
3. Run `scripts/install.sh custom`. The build checks that the three inputs exist and are not empty, then builds the model, the stored scenarios and the brief.

If you change the catalog or schema, regenerate the Genie agent definition first (see above). The bundle does not manage the `custom` schema, so `bundle destroy` never drops your input tables.

### Remove it

```bash
databricks bundle destroy -t demo
```

This removes what the bundle created. For the `criteo` and `custom` targets, the schema is not bundle-managed; drop it yourself if you want the data gone.

### Troubleshooting

| Symptom | Cause and fix |
|---|---|
| First deploy fails on `genie_spaces` with "table does not exist" | Expected on a fresh schema. `scripts/install.sh` handles it; by hand, run the job and deploy again. |
| `lookup: warehouse` fails | Your warehouse has another name. Pass `--var warehouse_id=<id>`. |
| Metric view creation fails | Metric views need a SQL warehouse on the current channel (serverless runtime DBR 17.2+ for the verify job). |
| `budget is outside what the caps allow: total spend must stay between $X and $Y` | The requested budget can't be spent within the caps. Raise `max_scale` or lower `min_scale`. |
| `primary_outcome is value but the booked table has no value` | Your booked table has no `value`. Set `primary_outcome=booked`. |

## How It Works

```mermaid
flowchart LR
  A[input_spend] --> D[campaign_daily]
  B[input_platform_conversions] --> D
  C[input_booked_conversions] --> D
  D --> RS[run_settings]
  D --> E[campaign_economics]
  D --> M[reconciliation_metrics<br/>metric view]
  D --> R[response_curves]
  RS --> F
  E --> F[plan_budget / budget_summary<br/>SQL functions]
  F --> BB[budget_brief<br/>SQL function]
  F --> S[scenario_summary, rebalance_plan,<br/>brief_next_10pct]
  BB --> S
  F --> T[truth_scores<br/>demo only]
  BB --> G
  M --> G[Genie agent]
  F --> G
  E --> H[AI/BI dashboard]
  M --> H
  S --> H
```

- **Two counts per campaign.** *Platform* conversions are what the ad platform claims. *Booked* conversions are what your records credit. Booked is your attribution, not proven incrementality.
- **One assumed curve.** Each campaign gets `outcome = outcome0 * (spend / spend0) ^ b`, anchored on its own history, with the same b for all. Under this assumption a campaign's marginal cost is its average cost divided by b, so the plan ranks campaigns by average cost on the chosen count. Each campaign stays within 50% to 150% of current spend unless you change the caps. Many campaigns end on a cap; for those the cap sets the amount.
- **b is an assumption.** The default is 0.5, with 0.3 and 0.7 as the range. `response_curves` fits b per campaign as a check. The fit is biased upward when spend follows demand. The planner does not use the fit.
- **Lag.** Booked outcomes arrive late. The model leaves out the newest `maturity_days` days (45 in the demo).
- **Scope.** Rankings and plans use campaigns with at least 30 booked conversions. Budgets and outcomes are totals for the mature window (`run_settings.period_days` days).

## Case Study: Criteo Display Data

The `criteo` target runs the same pipeline on the [Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/): 16.5M impressions, 675 campaigns, 31 days of spend. Platform = every conversion after a click. Booked = conversions the advertiser credited to Criteo. Spend is indexed to a $1M total. Details are in [docs/findings.md](docs/findings.md) and [docs/data-notes.md](docs/data-notes.md).

1. The advertiser credited 54% of post-click conversions. Among the 487 planned campaigns the share ran from 30% (10th percentile) to 79% (90th).
2. Planning the whole budget on the platform count cost 0.5% to 1.0% of booked conversions here and kept 95% of the plan's gain. The two counts rank most campaigns alike (CPA correlation 0.90).
3. Only 27 of 487 campaigns had enough clean spend variation to fit a curve. b stays an explicit assumption.

The Criteo data is not included. To reproduce: create the schema and a volume named `raw` in it, upload `criteo_attribution_dataset.tsv.gz` from [Hugging Face](https://huggingface.co/datasets/criteo/criteo-attribution-dataset), then run `scripts/install.sh criteo`.

## Tests and truth scoring

### Truth scoring (synthetic data)

The planner sees only each campaign's totals and one assumed b. Truth scoring holds its plans fixed and swaps in a hidden response curve per campaign. Every hidden curve passes through the campaign's observed spend and pipeline. An oracle that knows the hidden curves solves the same problem with the same budget and caps. Each cell below is the **share of attainable gain**: (plan − today) / (oracle − today). Pipeline against today is in brackets. Details: [docs/truth-scoring.md](docs/truth-scoring.md).

Add 10% to the budget:

| Hidden curve | pro_rata (+10% each) | platform_led (leads) | booked_led (SAOs) | value_led b = 0.5 (shipped) | oracle vs today |
|---|---|---|---|---|---|
| Assumed curve, b = 0.5 (`power_b05`) | 0.39 (+4.9%) | -0.17 (-2.1%) | 0.89 (+11.2%) | 1.00 (+12.6%) | +12.6% |
| Right shape, b varies (`power_mixed_b`) | 0.34 (+5.4%) | -0.10 (-1.5%) | 0.82 (+13.1%) | 0.93 (+14.9%) | +15.9% |
| Saturating, unrelated to efficiency (`hill_random`) | 0.40 (+4.7%) | -0.27 (-3.1%) | 0.74 (+8.7%) | 0.87 (+10.2%) | +11.8% |
| Best campaigns most saturated (`hill_saturated_winners`) | 0.73 (+3.6%) | -0.13 (-0.6%) | 0.49 (+2.4%) | 0.49 (+2.4%) | +4.9% |

Rebalance the current budget:

| Hidden curve | platform_led (leads) | booked_led (SAOs) | value_led b = 0.5 (shipped) | oracle vs today |
|---|---|---|---|---|
| `power_b05` | -1.10 (-8.9%) | 0.81 (+6.5%) | 1.00 (+8.1%) | +8.1% |
| `power_mixed_b` | -0.82 (-9.2%) | 0.74 (+8.3%) | 0.86 (+9.7%) | +11.2% |
| `hill_random` | -1.26 (-10.0%) | 0.46 (+3.6%) | 0.76 (+6.0%) | +7.9% |
| `hill_saturated_winners` | -3.72 (-5.3%) | -1.28 (-1.8%) | -1.30 (-1.9%) | +1.4% |

- When the shape is right and only b is wrong, the shipped plan captures 86% (rebalance) to 93% (next 10%) of the attainable gain.
- When the curve saturates but saturation is unrelated to efficiency, it captures 76% to 87%.
- When the most efficient campaigns are the most saturated, the method fails. Rebalancing loses 1.9% of pipeline against doing nothing. With 10% more budget it captures 49%, and raising every campaign by 10% does better (73%). The method cannot see saturation. Only experiments or a fitted model can.
- Planning on lead counts is worse than doing nothing in every world here. That size is planted in the synthetic data (the Content Syndication trap). It shows the mechanism, not a typical loss. On the Criteo data the same comparison costs under 1%.

### Tests

The `next-dollar verify` job runs these on demand: `databricks bundle run next_dollar_verify -t <target>`. Run it in CI or after you change SQL. The default install runs only a smoke test (`tests/smoke.sql`, plus `tests/smoke_demo.sql` on `demo`): the tables the dashboard and Genie read exist and have the expected shape, and `plan_budget` runs. Each test fails its job when its check fails. Results below are from the verify runs of 2026-12-09.

| File | Runs on | What it checks | Result |
|---|---|---|---|
| `tests/test_core.sql` | every dataset | C1–C14, C16: metric view and economics totals match the mature rows; plans spend the budget within the caps; platform-led and primary plans cover the same campaigns; `budget_summary` identities (gain and loss add up); the reference plan is never beaten on its own unit; scenario budgets; brief shape, numbers, days-to-detect formula and wording; the stored scenarios (one batched call) equal the live per-call `budget_summary`. | 15 of 15 pass on `demo` and `criteo` |
| `tests/test_synthetic.sql` | `demo` | S1–S15: planted lead-to-SAO rate and pipeline per SAO recovered (max error 2.5% and 3.8%); b recovered (78 fitted, median error 0.037, coverage 0.92); maturity cutoff (share 0.0362 in the newest 45 days against 0.0744); the Content Syndication trap at channel, plan and summary level; oracle feasibility and optimality; truth-scoring cases, including the one where the method fails. | 15 of 15 pass |
| `tests/test_claims_demo.sql` | `demo` | Every number this README and `docs/truth-scoring.md` quote for the demo, against the tables. | all pass |
| `tests/test_claims_criteo.sql` | `criteo` | Every Criteo number in this README, `docs/findings.md` and `docs/data-notes.md`, against the tables. | all pass |

C15 (bad arguments raise errors) is checked by hand: `budget_summary(score_on => 'platform')`, `plan_budget(optimize_on => 'x')` and `budget_brief(optimize_on => 'platform')` each fail with their error message.

### Genie held-out evaluation

Benchmarks share no question, SQL or argument values with the examples (`python scripts/build_genie.py --check` enforces this). Scored with the Genie benchmark evaluation (Beta) on 2026-12-08. "Judge" is the built-in grader. "By hand" re-grades each judge failure by reading Genie's SQL and result.

| Category | `demo` questions | `demo` passed (judge / by hand) | `criteo` questions | `criteo` passed (judge / by hand) |
|---|---|---|---|---|
| reconcile | 6 | 6 / 6 | 4 | 4 / 4 |
| scope | 1 | 1 / 1 | 1 | 1 / 1 |
| lag | 1 | 0 / 0 | – | – |
| what-if | 5 | 3 / 3 | 5 | 4 / 4 |
| brief | 1 | 0 / 1 | 1 | 0 / 1 |
| trap | 1 | 1 / 1 | 1 | 1 / 1 |
| truth | 1 | 0 / 1 | – | – |
| **Total** | **16** | **11 / 13** | **12** | **10 / 11** |

`demo` is the final of two runs. After the first run (also 11 of 16) the instructions got general rules: where recent, immature days live; never pass the string 'NULL'; use `budget_brief` for test timing; what the `truth_scores` columns mean. `criteo` was run once, with those instructions.

Failures:

- `demo`, lag: "Of the leads from the last 45 days, what share has become an opportunity so far?" Genie used the right table and filter but also filtered dates to the 45 days before today's date. The data ends in 2026-09, so the result was empty.
- `demo`, what-if: "Which five campaigns lose the most budget if we rebalance and allow pausing?" Genie passed the string `'NULL'` as `optimize_on`, and the call failed.
- `demo` and `criteo`, what-if: "How many campaigns hit their upper cap if we add 20%?" Genie filtered `cap_status = 'max'` instead of `'at_max'` and returned 0.
- Judge failures that were correct by hand: the brief questions (Genie returned the right rows with fewer or more columns), and the `demo` truth question (right plan, `pro_rata`, without the `assumed_b` column).
- Trap questions (they ask for the "real" number): asked again in chat, Genie called the number the advertiser's attribution and did not call it real. In the `criteo` eval run its SQL named the column `real_cpa`.

## Limits

- Campaign-level only. Channel effects, adstock and seasonality belong in an MMM.
- The planner knows nothing about auctions it has never seen. Past the caps, the data says nothing.
- The planner cannot see saturation. If the best campaigns are saturated it overfunds them (see [Truth scoring](#tests-and-truth-scoring)).
- Days-to-detect in the brief is rough: it assumes independent days and no other changes.
- Test before moving money: hold out part of a proposed shift and compare.

## Roadmap

- **Pluggable response curves:** use per-campaign b from `response_curves`, or import curves from PyMC-Marketing or Meridian output.
- **Time window and active-campaign rule.**
- **Input checks for custom installs** beyond existence: types, duplicates, date gaps.

## Contributing

1. Clone the repo and authenticate the Databricks CLI.
2. Run `scripts/install.sh demo` and then `databricks bundle run next_dollar_verify -t demo` against a workspace you control; every test must pass.
3. Open a pull request.

## License

Code: [Apache-2.0](LICENSE).

### Data licenses

| Data | License | Source |
|---|---|---|
| Synthetic sample | Apache-2.0 (generated by this repo) | [src/sample/generate_synthetic.sql](src/sample/generate_synthetic.sql) |
| Criteo Attribution Modeling for Bidding (case study only; not included) | CC BY-NC-SA 4.0 | Criteo AI Lab; Diemert, Meynet, Galland and Lefortier, "Attribution Modeling Increases Efficiency of Bidding in Display Advertising", AdKDD 2017 ([arXiv:1707.06409](https://arxiv.org/abs/1707.06409)) |

Tables, charts and findings derived from the Criteo dataset are shared under CC BY-NC-SA 4.0. The accelerator uses no third-party code libraries: it is SQL plus one Python runner notebook and two generator scripts.

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators.

## Disclaimer

This is an independent project, provided **as-is** for illustrative and educational purposes. It is not an official Databricks product, is not affiliated with or endorsed by Databricks or Criteo, and is not covered by any support or warranty. Review, test and adapt it before using it for budget decisions. The cost of running it in your workspace is your responsibility.
