# How it works

This page holds the detail that the README leaves out: what the accelerator adds, the Databricks features it uses, the model, the Criteo case study and the truth scoring of the synthetic data.

## What it adds

Next Dollar reconciles what your ad platforms report with what your own books show, then answers the question a marketing leader asks every month: **where should the next dollar go?** It checks that your data is fit to plan on, maps CRM campaigns to ad campaigns, and plans budget on your books' numbers. A planning function answers budget what-ifs and returns a brief a marketing leader can forward.

It is a decision layer, not a measurement model. It does not replace marketing mix modeling (Meridian, Robyn, PyMC-Marketing) or incrementality tests. Today it reads none of their output: the planner uses one assumed curve for every campaign. Importing measured curves is on the roadmap.

**The demo story:** a B2B company runs 80 campaigns in Paid Search, LinkedIn, Content Syndication, Review Sites and Webinars. In the mature 135 days the platforms report 176,906 leads. The books show 13,168 sales-accepted opportunities from ad campaigns and $487.5M of pipeline. In the same window a further 270 opportunities belong to four CRM campaigns with no ad campaign. They wait in the unmatched queue. 16 of the 80 campaigns carry a different ID in the CRM. An approved campaign map links them. Content Syndication has the cheapest leads ($58.52 each) and the least pipeline per unit of spend (7.43, against 16.83 to 40.76 for the other channels). You ask Genie where the next 10% of budget should go, what that plan would look like if you trusted lead counts, and for a brief you can forward. The data is synthetic and the trap is planted.

- **Platform counts and your books rank campaigns differently.** The gap differs by campaign and channel. In B2B the gap can be large: cheap leads are not cheap pipeline.
- **Which count you plan on matters more than the curve.** The planner assumes one diminishing-returns curve for every campaign. With that assumption it ranks campaigns by average outcome per unit of spend on your books' numbers, and caps decide how far money moves. It is a cap-bounded ranking, not a measured response model.
- **Most installs stop at the join.** Ad-platform campaign IDs rarely match CRM campaign IDs. Next Dollar keeps an approved campaign map, lists what is unmatched, and refuses to plan when too little of your booked outcome maps to spend.

The accelerator ships synthetic data with planted answers. It makes no ROI claim. Plans are scored against the planted curves, including cases where the method fails (see [Truth scoring](#truth-scoring-synthetic-data)). The Criteo case study in [docs/findings.md](findings.md) runs the same pipeline on public data.

### Capabilities

- **Reconciliation on two counts:** the platform count against booked outcome in one view. A metric view holds booked share, cost per platform conversion and per booked conversion, booked value and value per unit of spend, at any grain (campaign, channel, day, week, month).
- **Readiness gate:** input checks run as SQL on the warehouse before the model is built. A failed hard check stops the build, and the error names every failed check. Each check that does not pass has a next step. `readiness_report` lists every check. Details: [readiness.md](readiness.md).
- **Campaign map:** `campaign_map` holds approved links. `unmatched_campaigns` is the review queue. A proposal step suggests links with a confidence; a person approves them. Details: [mapping.md](mapping.md).
- **What-if planner:** `plan_budget(...)` returns a plan per campaign. `budget_summary(...)` returns one row: the gain, where it comes from, and the shortfall against the same budget planned on your books' numbers. Both take any budget change, caps, curve assumption and objective (booked conversions, booked value or the platform count).
- **Decision brief:** `budget_brief(...)` returns the largest moves, the gain range across curve assumptions, the campaigns pinned by caps, the caveats and a holdout test with rough days to detect.
- **Truth scoring:** on the synthetic data, plans are scored against planted response curves that the planner cannot see. The table under Tests reports the share of attainable gain per case, including a case where the method loses money.

### Built on native Databricks features

These support the core. They are not what makes it different.

- **Genie agent** with held-out benchmarks, trap questions and regression tests ([results](tests.md#genie-held-out-evaluation)).
- **AI/BI dashboard** with six pages. Compare budgets and downside, contrast channel costs, inspect campaign changes, read test results, verify inputs and reproduce the SQL. The separate growth scenario is at the bottom of Campaign moves.
- **SQL alerts** on match rate, booked share drift and pacing, with a daily build, off by default; `scripts/monitor.sh on` turns them on ([monitoring.md](monitoring.md)).
- **Value loop:** an accepted plan is stored with a time and a person; later builds read how booked conversions responded to the staged move ([value-loop.md](value-loop.md)).
- **Optional anomaly detection** on your source schema (`scripts/enable_anomaly_detection.sh`).
- **One-command bundle install.**

## AI helpers

- **Mapping proposals** (`ai_similarity`): suggests a link from each unmatched CRM campaign to an ad campaign, with a confidence. Proposal only. **Experimental:** on the synthetic names it found 7 of 16 mismatched campaigns with no wrong suggestion, below its 13 of 16 target ([docs/mapping.md](mapping.md)).
- **Setup agent** (`ai_query`): drafts the three `input_*` views and the campaign map as SQL text from your connector tables' column names and types. Proposal only.
- **Channel tags** (`ai_classify`): proposes a channel per campaign from its name. Proposal only.
- **Genie regression questions** (`ai_query`): rewrites the benchmark questions, for a person to review and commit. Proposal only.

No model output sets a budget, a curve or a plan number. Every AI output is stored with the model name and time, and a person approves it before it counts. Set `enable_ai=false` to turn all of it off; the install and every plan work without it. Tests check that plans are the same with AI on and off: every number within 1e-9 relative, every other value exact. Details and data flow: [ai-features.md](ai-features.md).

## Databricks terms used here

| Term | What it is here |
|---|---|
| **Unity Catalog** | Holds the input tables, model tables, metric view and functions, with permissions and lineage. |
| **Metric view** | `reconciliation_metrics`: governed measures for platform vs booked conversions. |
| **SQL table functions** | `plan_budget`, `budget_summary` and `budget_brief`: the planner and the decision brief, callable from SQL, dashboards and Genie. `plan_budget_many` and `budget_summary_many` are the batched engine behind them: they plan many argument sets in one query. |
| **SQL alerts** | Three alerts on match rate, booked share drift and pacing; paused by default. |
| **Notebooks** | `00_START_HERE` builds the sample. `01_budget_review` reads a build. `02_company_setup` handles tables, readiness, mapping, builds and approval. |
| **AI Functions** | `ai_similarity`, `ai_classify` and `ai_query`, used by the AI helpers only, never by the build. |
| **Genie agent** (formerly Genie space) | Natural-language questions over the tables, metric view and functions. |
| **AI/BI dashboard** | Budget review, Channels, Campaign moves, Test results, Data checks and SQL evidence. |
| **Jobs** | `next-dollar build`: loads inputs, resolves the campaign map, runs the readiness gate, builds the model, the value-loop views and the brief, and runs a smoke test, as SQL file tasks on the SQL warehouse. `next-dollar setup`: the AI helpers, on demand. `next-dollar verify`: build snapshots, AI proposals, the full test and claims suite, and the Genie eval, on demand. `next-dollar simulate` (demo): the value-loop simulation, on demand. |
| **Bundle** | `databricks.yml` and `resources/`: creates all of the above. |

## Core and premium

| | Core (free, open source, this repo) | Premium (planned, not built) |
|---|---|---|
| Reconciliation, planner, brief, truth scoring | Yes | Yes |
| Readiness gate and `readiness_report` | Yes | Yes |
| Campaign map, unmatched queue, AI proposals | Yes | Yes |
| Setup agent, channel tags | Yes | Yes |
| Alerts, anomaly detection script, Genie regression tests | Yes | Yes |
| Managed connectors (Lakeflow Connect templates) | No. You bring tables from any connector. | Reserved: `premium_connectors` |
| App for mapping approval and constraints | No. You approve in the Company setup notebook. | Reserved: `premium_app` |
| Marketplace listing | No | Reserved: `premium_marketplace` |

The three `premium_*` variables are reserved names. They do nothing today.

## The model

```mermaid
flowchart LR
  A[input_spend] --> D[campaign_daily]
  B[input_platform_conversions] --> D
  C[input_booked_conversions] --> CM[campaign_map_effective<br/>approved campaign_map]
  CM --> BM[input_booked_mapped]
  BM --> RG[readiness gate<br/>SQL task]
  A --> RG
  B --> RG
  RG --> D
  BM --> D
  CM --> U[unmatched_campaigns]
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
  subgraph AI["AI proposals (not read by the model)"]
    P1[campaign_map_proposals]
    P2[channel_tags]
    P3[setup_drafts]
  end
  style AI stroke-dasharray: 5 5
```

- **Two counts per campaign.** *Platform* conversions are what the ad platform claims. *Booked* conversions are what your records credit. Booked is your attribution, not proven incrementality.
- **The map and the gate come first.** Booked outcomes reach the model only through the approved campaign map. The readiness gate checks the inputs before the model is built; a failed hard check stops the build.
- **One assumed curve.** Each campaign gets `outcome = outcome0 * (spend / spend0) ^ b`, anchored on its own history, with the same b for all. Under this assumption a campaign's marginal cost is its average cost divided by b, so the plan ranks campaigns by average cost on the chosen count. Each campaign stays within 50% to 150% of current spend unless you change the caps. Many campaigns end on a cap; for those the cap sets the amount.
- **b is an assumption.** The default is 0.5, with 0.3 and 0.7 as the range. `response_curves` fits b per campaign as a check. The fit is biased upward when spend follows demand. The planner does not use the fit.
- **Lag.** Booked outcomes arrive late. The model leaves out the newest `maturity_days` days (45 in the demo).
- **Scope.** Rankings and plans use campaigns with at least 30 booked conversions. Budgets and outcomes are totals for the mature window (`run_settings.period_days` days).

## Case study: Criteo Display Data

The `criteo` target runs the same pipeline on the [Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/): 16.5M impressions, 675 campaigns, 31 days of spend. Platform = every conversion after a click. Booked = conversions the advertiser credited to Criteo. Criteo's `cost` field is a transformed price, not a currency, so spend is in cost units, indexed to a 1M total (`currency: none`). Details are in [findings.md](findings.md) and [data-notes.md](data-notes.md).

1. The advertiser credited 54% of post-click conversions. Among the 487 planned campaigns the share ran from 30% (10th percentile) to 79% (90th).
2. Planning the whole budget on the platform count cost 0.5% to 1.0% of booked conversions here and kept 95% of the plan's gain. The two counts rank most campaigns alike (CPA correlation 0.90).
3. Only 27 of 487 campaigns had enough clean spend variation to fit a curve. b stays an explicit assumption.

The Criteo data is not included. To reproduce: create the schema and a volume named `raw` in it, upload `criteo_attribution_dataset.tsv.gz` from [Hugging Face](https://huggingface.co/datasets/criteo/criteo-attribution-dataset), then run `scripts/install.sh criteo`.

## Truth scoring (synthetic data)

The planner sees only each campaign's totals and one assumed b. Truth scoring holds its plans fixed and swaps in a hidden response curve per campaign. Every hidden curve passes through the campaign's observed spend and pipeline. An oracle that knows the hidden curves solves the same problem with the same budget and caps. Each cell below is the **share of attainable gain**: (plan − today) / (oracle − today). Pipeline against today is in brackets. Details: [truth-scoring.md](truth-scoring.md).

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
