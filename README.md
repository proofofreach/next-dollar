# Where should the next dollar go?

A Databricks accelerator for marketing budgets. It reconciles what your ad platforms report with what your own books show, then lets you ask a Genie agent where the next dollar should go. Budget what-ifs ("add 10% and let the best campaigns double") run a governed optimizer live.

It is a decision layer, not a measurement model. It does not replace marketing mix modeling (Meridian, Robyn, PyMC-Marketing) or incrementality tests. It uses their output well.

## What you get

| Piece | What it does | Source |
|---|---|---|
| Input contract | Three tables: spend, platform-reported conversions, booked conversions, per campaign per day | [docs/input-contract.md](docs/input-contract.md) |
| Core model | `campaign_daily`, `campaign_economics`, `attribution_swing` | [src/core/20_gold.sql](src/core/20_gold.sql) |
| Reconciliation metric view | Governed measures: booked share, overclaimed conversions, CPA on each view, spend without booked credit | [src/core/30_reconciliation.sql](src/core/30_reconciliation.sql) |
| Live optimizer | `plan_budget(...)` per-campaign plan and `budget_summary(...)` one-row answer, for any budget change, cap, elasticity or objective | [src/core/40_functions.sql](src/core/40_functions.sql) |
| Reference scenarios | Rebalance and +10% at b = 0.3, 0.5, 0.7, on booked and on platform numbers | [src/core/50_scenarios.sql](src/core/50_scenarios.sql) |
| Response-curve check | Per-campaign fitted b with intervals, and why a fit failed | [src/core/60_response_fit.sql](src/core/60_response_fit.sql) |
| Dashboard | One page: reconciliation, ranking swing, next 10%, rebalance plan | [scripts/build_dashboard.py](scripts/build_dashboard.py) |
| Genie agent | Plain-English questions; calls the optimizer for what-ifs; 8 benchmark questions | [scripts/build_genie.py](scripts/build_genie.py) |
| Synthetic sample + tests | 120 campaigns, 4 channels, 90 days with planted answers; 6 tests check the pipeline recovers them | [src/sample](src/sample), [src/tests](src/tests) |

## Install (about 10 minutes, works on Free Edition)

```bash
git clone https://github.com/proofofreach/next-dollar && cd next-dollar
databricks auth login --host <your-workspace-url>

databricks bundle deploy -t demo              # schema, job, dashboard (the Genie agent waits for tables)
databricks bundle run next_dollar_build -t demo
databricks bundle deploy -t demo              # creates the Genie agent now that its tables exist
```

The `demo` target uses the synthetic sample. To use your own data, build the three input tables or views (see [docs/input-contract.md](docs/input-contract.md)), set `dataset: custom` and your `catalog` and `schema`, and regenerate the Genie file:

```bash
python scripts/build_genie.py --catalog <catalog> --schema <schema> --dataset custom > resources/genie/<target>.geniespace.json
```

The bundle looks up a warehouse named "Serverless Starter Warehouse". Override `warehouse_id` if yours has another name.

## How it decides

- **Two counts per campaign.** *Platform* conversions are what the ad platform claims. *Booked* conversions are what your records credit. Booked is your attribution, not proven incrementality.
- **Marginal, not average, cost.** Each campaign gets a diminishing-returns curve anchored on its own history: `conversions = c0 * (spend / spend0) ^ b`. Each dollar goes to the lowest marginal CPA. Each campaign stays within 50% to 150% of current spend unless you say otherwise.
- **b is an assumption.** The default is 0.5, with 0.3 and 0.7 as the range. `response_curves` fits b per campaign from daily spend changes as a check. The fit is biased upward when spend follows demand, which is normal in real accounts.
- **Scope.** Rankings and plans use campaigns with at least 30 booked conversions.

## Case study: Criteo display data

The `criteo` target runs the same pipeline on the [Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/): 16.5M impressions, 675 campaigns, 30 days. Platform = every conversion after a click; booked = conversions the advertiser credited to Criteo. Spend is indexed to a $1M total. Details: [docs/findings.md](docs/findings.md) and [docs/data-notes.md](docs/data-notes.md).

1. The advertiser credited 54% of post-click conversions. The share ran from 26% to 77% between the 10th- and 90th-percentile campaigns.
2. The next 10% of budget, allocated on the platform count, bought 39% to 43% fewer booked conversions than the same money allocated on booked numbers, under every curve assumption tested.
3. After rebalancing, the next 10% cost 3 to 8 times the average CPA ($13.63 to $31.29 per booked conversion against $4.04). The direction is robust; the size depends on the assumed curve.
4. Only 27 of 487 campaigns had enough clean spend variation to fit a curve. One month of real data cannot estimate response curves, which is why b stays an explicit assumption.

The Criteo data is not included. To reproduce, upload `criteo_attribution_dataset.tsv.gz` to a volume named `raw` in the target schema and deploy with `-t criteo`.

## Limits

- Campaign-level only. Channel-level effects, adstock and seasonality belong in an MMM; import its curves rather than trusting the default b.
- The optimizer does not know about auctions it has never seen. Past the caps, the data says nothing.
- Test before moving real money: hold out part of a proposed shift and compare.

## License

Code: [Apache-2.0](LICENSE). The Criteo case-study outputs (tables, charts and findings derived from the dataset) are CC BY-NC-SA 4.0, with credit to Criteo AI Lab and Diemert, Meynet, Galland and Lefortier, "Attribution Modeling Increases Efficiency of Bidding in Display Advertising", AdKDD 2017 ([arXiv:1707.06409](https://arxiv.org/abs/1707.06409)).

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators. It is not affiliated with Databricks or Criteo.
