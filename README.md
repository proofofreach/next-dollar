# Next Dollar: Budget Decisions on Databricks

[![Built on Databricks](https://img.shields.io/badge/Built_on-Databricks-FF3621?style=for-the-badge&logo=databricks)](https://databricks.com)
[![Unity Catalog](https://img.shields.io/badge/Unity_Catalog-Enabled-00A1C9?style=for-the-badge)](https://docs.databricks.com/en/data-governance/unity-catalog/index.html)
[![Serverless](https://img.shields.io/badge/Serverless-Compute-00C851?style=for-the-badge)](https://docs.databricks.com/en/compute/serverless.html)
[![Free Edition](https://img.shields.io/badge/Runs_on-Free_Edition-6E40C9?style=for-the-badge)](https://www.databricks.com/learn/free-edition)

## What It Does

Next Dollar reconciles what your ad platforms report with what your own books show, then answers the question a marketing leader asks every month: **where should the next dollar go?** Ask a Genie agent in plain English. Budget what-ifs ("add 10% and let the best campaigns double") run a governed optimizer live, instead of looking up a stored scenario.

It is a decision layer, not a measurement model. It does not replace marketing mix modeling (Meridian, Robyn, PyMC-Marketing) or incrementality tests; it puts their output to work.

**The demo story:** you run 120 campaigns across Search, Social, Display and Video. The platforms report 288,600 conversions; your books show 157,500. Display has the lowest CPA on platform numbers ($39.60) and the highest in the books ($107.80). You ask Genie where the next 10% of budget should go, then what that money would buy if you trusted the platform report instead.

<!-- Screenshot: add docs/screenshots/dashboard.png and docs/screenshots/genie.png -->

## Why It Matters

- **Platform reports overclaim, unevenly.** The gap between reported and booked conversions differs by campaign and channel, so rankings change depending on whose count you trust. Budget follows the ranking.
- **Average CPA is the wrong number for the next dollar.** Returns diminish. The marginal cost of new budget is a multiple of the average, and it varies by campaign.
- **Answers need to be governed.** Definitions of "conversion" live in a metric view, and budget logic lives in Unity Catalog functions, so the dashboard, Genie and SQL users get the same numbers.

The accelerator ships **synthetic** data with planted answers and asserts no ROI figures. The Criteo case study below shows the method on real public data.

## Key Capabilities

- **Reconciliation metric view:** booked share, overclaimed conversions, CPA on each count, and spend without booked credit, at any grain (campaign, channel, day, week, month).
- **Live optimizer:** `plan_budget(...)` returns a per-campaign plan; `budget_summary(...)` returns a one-row answer. Both take any budget change (dollars or percent), caps, diminishing-returns assumption and objective, and report what trusting the platform report would cost.
- **Genie agent:** sample questions, worked examples and 8 benchmark questions; calls the optimizer for what-ifs. It scores 8 of 8 on both bundled datasets.
- **AI/BI dashboard:** reconciliation by channel and week, the ranking swing, the next 10% under three assumptions, and the rebalance plan.
- **Response-curve check:** fits each campaign's diminishing-returns exponent from daily spend changes, with an interval and a reason when the fit is not usable.
- **Tested:** six tests run in the build job and check that the pipeline recovers the planted answers and that the optimizer obeys its budget and caps.

### Databricks terms used here

| Term | What it is here |
|---|---|
| **Unity Catalog** | Holds the input tables, model tables, metric view and functions, with permissions and lineage. |
| **Metric view** | `reconciliation_metrics`: governed measures for platform vs booked conversions. |
| **SQL table functions** | `plan_budget` and `budget_summary`: the optimizer, callable from SQL, dashboards and Genie. |
| **Genie agent** (formerly Genie space) | Natural-language questions over the tables, metric view and functions. |
| **AI/BI dashboard** | The one-page view of reconciliation and the budget plan. |
| **Job** | `next-dollar build`: loads inputs, builds the model, runs the tests. Serverless. |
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

The script deploys the bundle, runs the build job (synthetic data, model, optimizer, tests), and deploys again to create the Genie agent, which needs its tables to exist first. It takes about 4 minutes and prints the links. The sample data is under 1 MB.

### What gets created

| Resource | Name (demo target) | Notes |
|---|---|---|
| Schema | `workspace.next_dollar_demo` | Input tables, model tables, metric view, functions, scenarios, tests' ground truth. |
| Job | `next-dollar build (demo)` | Serverless notebook tasks: `load_inputs`, `build_core`, `run_tests`. |
| AI/BI dashboard | `Where should the next dollar go? (demo)` | Runs on your SQL warehouse. |
| Genie agent | `Next dollar: budget questions (demo)` | Tables, metric view and both functions attached. |

### Configuration

Set these in `databricks.yml` or pass `--var name=value` to `scripts/install.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `catalog` | `workspace` | Catalog for everything. |
| `schema` | `next_dollar_demo` | Schema for everything. |
| `dataset` | `demo` | `demo` (synthetic), `criteo` (case study) or `custom` (your own input tables). |
| `warehouse_id` | looks up "Serverless Starter Warehouse" | SQL warehouse for the dashboard and Genie agent. |

The Genie agent definition names tables by catalog and schema. If you change either, regenerate it:

```bash
python scripts/build_genie.py --catalog <catalog> --schema <schema> --dataset custom > resources/genie/<target>.geniespace.json
```

### Use your own data

Create three tables or views in the target schema: `input_spend`, `input_platform_conversions` and `input_booked_conversions`, one row per campaign per day. The columns, rules and an example mapping from Google Ads and Salesforce are in [docs/input-contract.md](docs/input-contract.md). Then set `dataset: custom` and run the installer.

### Remove it

```bash
databricks bundle destroy -t demo
```

This removes what the bundle created. For the `criteo` target, the schema is not bundle-managed; drop it yourself if you want the data gone.

### Troubleshooting

| Symptom | Cause and fix |
|---|---|
| First deploy fails on `genie_spaces` with "table does not exist" | Expected on a fresh schema. `scripts/install.sh` handles it; by hand, run the job and deploy again. |
| `lookup: warehouse` fails | Your warehouse has another name. Pass `--var warehouse_id=<id>`. |
| Metric view creation fails | Metric views need a recent serverless runtime (DBR 17.2+). |
| `budget is outside what the caps allow` | The requested budget can't be spent within the caps. Raise `max_scale` or lower `min_scale`. |

## How It Works

```mermaid
flowchart LR
  A[input_spend] --> D[campaign_daily]
  B[input_platform_conversions] --> D
  C[input_booked_conversions] --> D
  D --> E[campaign_economics]
  D --> M[reconciliation_metrics<br/>metric view]
  D --> R[response_curves]
  E --> F[plan_budget / budget_summary<br/>SQL functions]
  F --> S[scenario_summary, rebalance_plan]
  M --> G[Genie agent]
  F --> G
  E --> H[AI/BI dashboard]
  M --> H
  S --> H
```

- **Two counts per campaign.** *Platform* conversions are what the ad platform claims. *Booked* conversions are what your records credit. Booked is your attribution, not proven incrementality.
- **Marginal, not average, cost.** Each campaign gets a diminishing-returns curve anchored on its own history: `conversions = c0 * (spend / spend0) ^ b`. Each dollar goes to the lowest marginal CPA until the budget is spent. Each campaign stays within 50% to 150% of current spend unless you change the caps.
- **b is an assumption.** The default is 0.5, with 0.3 and 0.7 as the range. `response_curves` fits b per campaign as a check. The fit is biased upward when spend follows demand, which is normal in real accounts, so import curves from an MMM or experiments when you have them.
- **Scope.** Rankings and plans use campaigns with at least 30 booked conversions.

## Case Study: Criteo Display Data

The `criteo` target runs the same pipeline on the [Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/): 16.5M impressions, 675 campaigns, 30 days. Platform = every conversion after a click; booked = conversions the advertiser credited to Criteo. Spend is indexed to a $1M total. Details: [docs/findings.md](docs/findings.md) and [docs/data-notes.md](docs/data-notes.md).

1. The advertiser credited 54% of post-click conversions. The share ran from 26% to 77% between the 10th- and 90th-percentile campaigns.
2. The next 10% of budget, allocated on the platform count, bought 39% to 43% fewer booked conversions than the same money allocated on booked numbers, under every curve assumption tested.
3. After rebalancing, the next 10% cost 3 to 8 times the average CPA ($13.63 to $31.29 per booked conversion against $4.04). The direction is robust; the size depends on the assumed curve.
4. Only 27 of 487 campaigns had enough clean spend variation to fit a curve. One month of reporting data cannot estimate response curves, which is why b stays an explicit assumption.

The Criteo data is not included. To reproduce: create the schema and a volume named `raw` in it, upload `criteo_attribution_dataset.tsv.gz` from [Hugging Face](https://huggingface.co/datasets/criteo/criteo-attribution-dataset), then run `scripts/install.sh criteo`.

## Tests

The `run_tests` task in the build job runs [src/tests/test_synthetic.sql](src/tests/test_synthetic.sql) on the demo target. Each check raises an error on failure, so a failed check fails the job.

| Check | Current result |
|---|---|
| Booked share recovered per campaign | max error 0.016 |
| Response exponent recovered where the fit is usable | median error 0.048; 93% of intervals contain the truth |
| Metric view totals match the base table | match |
| Optimizer spends the budget and respects the caps | within 1% |
| Optimizing on booked numbers beats optimizing on platform numbers | platform-led plan loses 974 booked conversions |
| Reference scenarios spend what they say | match |

## Limits

- Campaign-level only. Channel effects, adstock and seasonality belong in an MMM.
- The optimizer knows nothing about auctions it has never seen. Past the caps, the data says nothing.
- Test before moving real money: hold out part of a proposed shift and compare.

## Roadmap

- **B2B variant:** pipeline or opportunities as the booked conversion, with lag-aware cohorts.
- **Pluggable response curves:** use per-campaign b from `response_curves`, or import curves from PyMC-Marketing or Meridian output.
- **Test plan output:** a `test_plan(...)` function that turns a proposed move into a holdout design with the days needed to detect it.

## Contributing

1. Clone the repo and authenticate the Databricks CLI.
2. Run `scripts/install.sh demo` against a workspace you control; the tests must pass.
3. Open a pull request.

## License

Code: [Apache-2.0](LICENSE).

### Data licenses

| Data | License | Source |
|---|---|---|
| Synthetic sample | Apache-2.0 (generated by this repo) | [src/sample/generate_synthetic.sql](src/sample/generate_synthetic.sql) |
| Criteo Attribution Modeling for Bidding (case study only; not included) | CC BY-NC-SA 4.0 | Criteo AI Lab; Diemert, Meynet, Galland and Lefortier, "Attribution Modeling Increases Efficiency of Bidding in Display Advertising", AdKDD 2017 ([arXiv:1707.06409](https://arxiv.org/abs/1707.06409)) |

Tables, charts and findings derived from the Criteo dataset are shared under CC BY-NC-SA 4.0. The accelerator uses no third-party code libraries: it is SQL plus one Python runner notebook.

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators.

## Disclaimer

This is an independent project, provided **as-is** for illustrative and educational purposes. It is not an official Databricks product, is not affiliated with or endorsed by Databricks or Criteo, and is not covered by any support or warranty. Review, test and adapt it before using it for real budget decisions. The cost of running it in your workspace is your responsibility.
