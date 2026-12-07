# Where should the next dollar go?

A budget-allocation tool for display advertising, built on Databricks with real Criteo traffic data. Ask Genie a budget question in plain English ("what if we add $250K and let the best campaigns double?") and it runs a governed optimizer live.

**Question:** a marketing leader has a fixed budget across several hundred campaigns. Which campaigns earn their spend? How much does the answer depend on whose conversion count you trust? Where should the next $100K go?

## Findings

Spend is indexed: the 30-day total is rescaled to $1M. Details and limits are in [docs/findings.md](docs/findings.md).

1. **The vendor's numbers and the advertiser's numbers disagree where budget moves.** The advertiser credited only 54% of post-click conversions to Criteo, and the share runs from 26% to 77% between the 10th- and 90th-percentile campaigns. 75 campaigns ($197K) look better in the vendor's post-click view than in the advertiser's credited view. C008 shows a $3.09 CPA on the vendor's numbers and $12.31 on the advertiser's.
Findings 2 and 5 are illustrative: they depend on the assumed curve and on treating separate advertisers as one portfolio.

2. **Rebalance before you add budget.** Moving about $200K between existing campaigns adds about 35,800 credited conversions (+15%) in the central case.
3. **The next $100K is expensive.** After rebalancing, it costs $19.06 per credited conversion, against a $4.23 average.
4. **If you optimize on the vendor's numbers, the new money buys 38% fewer credited conversions** (36% to 40% across the assumptions).
5. **A $150K cut, rebalanced, still beats today.** With $791K instead of $941K, the rebalanced plan gets 25,350 more credited conversions (+11%) than the current plan.

## What's built

| Layer | Object | Source |
|---|---|---|
| Raw | `workspace.next_dollar.impressions_bronze` (16.47M rows) | [sql/01_bronze.sql](sql/01_bronze.sql) |
| Clean | `impressions_silver`, `conversion_credit_silver` | [sql/02_silver.sql](sql/02_silver.sql) |
| Reporting | `campaign_economics_gold`, `attribution_swing_gold`, `daily_trend_gold` | [sql/03_gold.sql](sql/03_gold.sql) |
| Reallocation | `reallocation_plan_gold`, `reallocation_summary_gold` | [notebooks/04_reallocation.py](notebooks/04_reallocation.py) |
| Dashboard | AI/BI dashboard, one page | [scripts/build_dashboard.py](scripts/build_dashboard.py) |
| Live optimizer | `plan_budget(...)` per-campaign plan, `budget_summary(...)` one-row answer: any budget, cap, elasticity or objective | [sql/05_functions.sql](sql/05_functions.sql) |
| Genie agent (formerly Genie space) | Plain-English budget questions; calls the optimizer for what-ifs; 9 benchmark questions | [scripts/build_genie.py](scripts/build_genie.py) |

## Method

- **Two credit views.** *Post-click*: every conversion after a click, which is closer to a vendor report. *Credited*: only conversions the advertiser credited to Criteo. Paths almost never cross campaigns (99.3% touch one), so the usual last-click vs. equal-credit comparison changes almost nothing here. See [docs/data-notes.md](docs/data-notes.md).
- **Reallocation.** Each campaign gets a diminishing-returns curve anchored on its observed month: `conversions = c0 * (spend / spend0) ^ b`. Each dollar goes to the lowest marginal CPA. Each campaign stays within 50% to 150% of today's spend. `b` is assumed (0.3, 0.5 and 0.7), not estimated. The notebook stores the reference scenarios; the SQL functions run the same method on demand (log-grid bracketing plus interpolation instead of bisection) and match the notebook to within 2 conversions.
- **Scope.** Only the 487 campaigns with at least 30 credited conversions (94% of spend) are ranked and reallocated.

## Limits

- Campaign IDs are anonymized and cost is a transformed unit. The results show method and judgment, not findings about real advertisers.
- In reality the campaigns belong to separate advertisers, so treating them as one portfolio is a method demo.
- One month of data cannot identify a response curve. Run a holdout test before moving real money.

## Run it

```bash
databricks auth login --host <workspace-url> --profile next-dollar
export DATABRICKS_CONFIG_PROFILE=next-dollar
# put criteo_attribution_dataset.tsv.gz in /Volumes/workspace/next_dollar/raw/ first
scripts/dbsql -f sql/01_bronze.sql && scripts/dbsql -f sql/02_silver.sql && scripts/dbsql -f sql/03_gold.sql
scripts/dbsql -f sql/05_functions.sql
# then run notebooks/04_reallocation.py on serverless compute

# ask the optimizer directly
scripts/dbsql "select * from workspace.next_dollar.budget_summary(250000, 0.5, 2.0, 0.5, 'credited')"
```

## Data and license

[Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/), released by Criteo AI Lab with Diemert, Meynet, Galland and Lefortier, "Attribution Modeling Increases Efficiency of Bidding in Display Advertising", AdKDD 2017 ([arXiv:1707.06409](https://arxiv.org/abs/1707.06409)). The data is licensed CC BY-NC-SA 4.0, so the tables, charts and findings derived from it stay under CC BY-NC-SA 4.0 with credit to Criteo. The code gets a separate open-source license before public release. The raw data is not included.

This builds on Databricks' [Multi-touch Attribution solution accelerator](https://github.com/databricks-industry-solutions/multi-touch-attribution), which uses synthetic data.
