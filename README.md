# Next Dollar: Budget Decisions on Databricks

[![Built on Databricks](https://img.shields.io/badge/Built_on-Databricks-FF3621?style=for-the-badge&logo=databricks)](https://databricks.com)
[![Unity Catalog](https://img.shields.io/badge/Unity_Catalog-Enabled-00A1C9?style=for-the-badge)](https://docs.databricks.com/en/data-governance/unity-catalog/index.html)
[![Serverless](https://img.shields.io/badge/Serverless-Compute-00C851?style=for-the-badge)](https://docs.databricks.com/en/compute/serverless.html)
[![Free Edition](https://img.shields.io/badge/Runs_on-Free_Edition-6E40C9?style=for-the-badge)](https://www.databricks.com/learn/free-edition)

## What It Does

Next Dollar reconciles what your ad platforms report with what your own books show, then answers the question a marketing leader asks every month: **where should the next dollar go?** It checks that your data is fit to plan on, maps CRM campaigns to ad campaigns, and plans budget on your books' numbers. A planning function answers budget what-ifs and returns a brief a marketing leader can forward.

It is a decision layer, not a measurement model. It does not replace marketing mix modeling (Meridian, Robyn, PyMC-Marketing) or incrementality tests. Today it reads none of their output: the planner uses one assumed curve for every campaign. Importing measured curves is on the roadmap.

**The demo story:** a B2B company runs 80 campaigns in Paid Search, LinkedIn, Content Syndication, Review Sites and Webinars. In the mature 135 days the platforms report 176,906 leads. The books show 13,168 sales-accepted opportunities from ad campaigns and $487.5M of pipeline. In the same window a further 270 opportunities belong to four CRM campaigns with no ad campaign. They wait in the unmatched queue. 16 of the 80 campaigns carry a different ID in the CRM. An approved campaign map links them. Content Syndication has the cheapest leads ($58.52 each) and the least pipeline per unit of spend (7.43, against 16.83 to 40.76 for the other channels). You ask Genie where the next 10% of budget should go, what that plan would look like if you trusted lead counts, and for a brief you can forward. The data is synthetic and the trap is planted.

<!-- Screenshot: add docs/screenshots/dashboard.png and docs/screenshots/genie.png -->

## Why It Matters

- **Platform counts and your books rank campaigns differently.** The gap differs by campaign and channel. In B2B the gap can be large: cheap leads are not cheap pipeline.
- **Which count you plan on matters more than the curve.** The planner assumes one diminishing-returns curve for every campaign. With that assumption it ranks campaigns by average outcome per unit of spend on your books' numbers, and caps decide how far money moves. It is a cap-bounded ranking, not a measured response model.
- **Most installs stop at the join.** Ad-platform campaign IDs rarely match CRM campaign IDs. Next Dollar keeps an approved campaign map, lists what is unmatched, and refuses to plan when too little of your booked outcome maps to spend.

The accelerator ships synthetic data with planted answers. It makes no ROI claim. Plans are scored against the planted curves, including cases where the method fails (see [Truth scoring](#tests-and-truth-scoring)). The Criteo case study in [docs/findings.md](docs/findings.md) runs the same pipeline on public data.

## Key Capabilities

### What it adds

- **Reconciliation on two counts:** the platform count against booked outcome in one view. A metric view holds booked share, cost per platform conversion and per booked conversion, booked value and value per unit of spend, at any grain (campaign, channel, day, week, month).
- **Readiness gate:** input checks run before the model is built, as native pipeline expectations. Hard failures stop the build and name the check. `readiness_report` lists every check. Details: [docs/readiness.md](docs/readiness.md).
- **Campaign map:** `campaign_map` holds approved links. `unmatched_campaigns` is the review queue. A proposal step suggests links with a confidence; a person approves them. Details: [docs/mapping.md](docs/mapping.md).
- **What-if planner:** `plan_budget(...)` returns a plan per campaign. `budget_summary(...)` returns one row: the gain, where it comes from, and the shortfall against the same budget planned on your books' numbers. Both take any budget change, caps, curve assumption and objective (booked conversions, booked value or the platform count).
- **Decision brief:** `budget_brief(...)` returns the largest moves, the gain range across curve assumptions, the campaigns pinned by caps, the caveats and a holdout test with rough days to detect.
- **Truth scoring:** on the synthetic data, plans are scored against planted response curves that the planner cannot see. The table under Tests reports the share of attainable gain per case, including a case where the method loses money.

### Built on native Databricks features

These support the core. They are not what makes it different.

- **Genie agent** with held-out benchmarks, trap questions and regression tests ([results](#genie-held-out-evaluation)).
- **AI/BI dashboard:** reconciliation by channel, the ranking swing, the plan for the next 10% under three curve assumptions, the decision brief, the input checks and the unmatched queue, and (demo) the truth-scoring result.
- **SQL alerts** on match rate, booked share drift and pacing, paused by default ([docs/monitoring.md](docs/monitoring.md)).
- **Optional anomaly detection** on your source schema (`scripts/enable_anomaly_detection.sh`).
- **One-command bundle install.**

## AI helpers

- **Mapping proposals** (`ai_similarity`): suggests a link from each unmatched CRM campaign to an ad campaign, with a confidence. Proposal only. **Experimental:** on the synthetic names it found 7 of 16 mismatched campaigns with no wrong suggestion, below its 13 of 16 target ([docs/mapping.md](docs/mapping.md)).
- **Setup agent** (`ai_query`): drafts the three `input_*` views and the campaign map as SQL text from your connector tables' column names and types. Proposal only.
- **Channel tags** (`ai_classify`): proposes a channel per campaign from its name. Proposal only.
- **Genie regression questions** (`ai_query`): rewrites the benchmark questions, for a person to review and commit. Proposal only.

No model output sets a budget, a curve or a plan number. Every AI output is stored with the model name and time, and a person approves it before it counts. Set `enable_ai=false` to turn all of it off; the install and every plan work without it. Tests check that plans are the same with AI on and off: every number within 1e-9 relative, every other value exact. Details and data flow: [docs/ai-features.md](docs/ai-features.md).

### Databricks terms used here

| Term | What it is here |
|---|---|
| **Unity Catalog** | Holds the input tables, model tables, metric view and functions, with permissions and lineage. |
| **Metric view** | `reconciliation_metrics`: governed measures for platform vs booked conversions. |
| **SQL table functions** | `plan_budget`, `budget_summary` and `budget_brief`: the planner and the decision brief, callable from SQL, dashboards and Genie. `plan_budget_many` and `budget_summary_many` are the batched engine behind them: they plan many argument sets in one query. |
| **Lakeflow pipeline** | `next-dollar readiness`: the input checks, as expectations. |
| **SQL alerts** | Three alerts on match rate, booked share drift and pacing; paused by default. |
| **AI Functions** | `ai_similarity`, `ai_classify` and `ai_query`, used by the AI helpers only, never by the build. |
| **Genie agent** (formerly Genie space) | Natural-language questions over the tables, metric view and functions. |
| **AI/BI dashboard** | The one-page view of reconciliation and the budget plan. |
| **Jobs** | `next-dollar build`: loads inputs, resolves the campaign map, runs the readiness gate, builds the model and runs a smoke test, as SQL file tasks on the SQL warehouse plus one pipeline task. `next-dollar setup`: the AI helpers, on demand. `next-dollar verify`: AI proposals, the full test and claims suite, and the Genie eval, on demand. |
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
| App for mapping approval and constraints | No. You approve in SQL. | Reserved: `premium_app` |
| Marketplace listing | No | Reserved: `premium_marketplace` |

The three `premium_*` variables are reserved names. They do nothing today.

## Install in Your Workspace

### What you need

| | |
|---|---|
| **Workspace** | Any cloud, including [Free Edition](https://www.databricks.com/learn/free-edition), with Unity Catalog and serverless compute. |
| **Permissions** | `USE CATALOG` and `CREATE SCHEMA` on the target catalog, and permission to create jobs, dashboards and Genie agents. |
| **On your machine** | [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) v1.30 or later, git, `jq` and Python 3 (for `scripts/dbsql`). |

Free Edition is for trials and learning. Databricks does not allow commercial use of Free Edition.

### Quick start

```bash
git clone https://github.com/proofofreach/next-dollar.git && cd next-dollar
databricks auth login --host https://<your-workspace-url>
scripts/install.sh demo
```

The script deploys the bundle, runs the build job (synthetic data, model, planning functions, stored scenarios and brief, truth scoring, smoke test), and deploys again to create the Genie agent, which needs its tables to exist first. It takes 3 to 4.5 minutes and prints the links (measured on Free Edition with the Serverless Starter Warehouse, 2026-12-10, median of three runs: 208 s for `demo`, 250 s for `criteo`, 177 s for `custom` on 80 campaigns). The readiness gate takes 60 to 85 s of that, mostly pipeline start. A cold warehouse adds about a minute to the first run. The sample data is under 2 MB.

The build runs as SQL file tasks on your SQL warehouse, in one chain, with the readiness gate as one pipeline task before the model. The full test and claims suite is a separate job: `databricks bundle run next_dollar_verify -t demo` (about 14 minutes on serverless compute, including the AI proposals and the Genie eval). Run it in CI or after you change SQL.

### What gets created

| Resource | Name (demo target) | Notes |
|---|---|---|
| Schema | `workspace.next_dollar_demo` | Input tables, campaign map (`campaign_map`, `campaign_map_effective`, `input_booked_mapped`, `unmatched_campaigns`), readiness tables (`readiness_report`, `readiness_measures`, `readiness_gate`), model tables, metric view, functions, scenarios, the stored brief, `build_fingerprint` and the `build_snapshot_*` shallow clones that the AI isolation test compares, tests' ground truth, truth-scoring tables, and the AI proposal tables once the setup job runs (`campaign_map_proposals`, `channel_tags`, `setup_drafts`, `ai_run_log`). |
| Pipeline | `next-dollar readiness (demo)` | The readiness gate. Serverless, triggered; only the build job starts it. |
| Job | `next-dollar build (demo)` | `load_inputs`, `mapping`, `readiness_gate` (pipeline task), `gold`, `metric_view`, `planner`, `brief`, `scenarios`, `response_fit`, `smoke_test`, and on `demo` `truth_scoring` and `smoke_test_truth`. No task calls an AI function. |
| Job | `next-dollar setup (demo)` | The AI helpers: mapping proposals, channel tags, setup drafts. On demand. |
| Job | `next-dollar verify (demo)` | AI proposals, the full test and claims suite, and the Genie eval. Run it on demand; see [Tests](#tests). |
| SQL alerts | `Next dollar: booked match rate (demo)`, `... booked share drift (demo)`, `... spend pacing (demo)` | Paused. See [docs/monitoring.md](docs/monitoring.md). |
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
| `value_label` | `pipeline value` | Word for booked value in brief text. |
| `currency` | `USD` (`none` on `criteo`) | ISO 4217 code of spend and booked value, or `none` for unitless cost. All inputs must use one currency; nothing is converted. It sets the money format in the brief; regenerate the dashboard and Genie definitions with `--currency` when you change it. |
| `warehouse_id` | looks up "Serverless Starter Warehouse" | SQL warehouse for the build job, the alerts, the dashboard and the Genie agent. |
| `min_match_rate` | `0.80` | Hard check: share of booked outcome that maps to a spend campaign. |
| `min_date_coverage` | `0.90` | Hard check: share of days in the spend range that have spend. |
| `min_period_days` | `28` | Hard check: minimum mature window in days. |
| `tieout_tolerance` | `0.02` | Hard check: allowed relative gap against the CRM reference in `readiness_reference`, when you supply one. |
| `map_review_threshold` | `0.60` | Mapping proposals below this confidence are stored but not suggested. |
| `map_auto_approve_threshold` | empty | Empty: nothing is approved without a person. A number between 0.5 and 1 lets the proposal step approve top proposals at or above it. See [docs/mapping.md](docs/mapping.md). |
| `enable_ai` | `true` | `false` skips every AI step. |
| `llm_endpoint` | `databricks-meta-llama-3-3-70b-instruct` | Chat model for `ai_query` (setup agent, Genie regression questions). |
| `embedding_endpoint` | `databricks-gte-large-en` | Embedding model for the optional Vector Search index ([docs/mapping.md](docs/mapping.md)). |
| `enable_vector_search` | `false` | `true` adds Vector Search candidates to the mapping proposals. Run `scripts/setup_vector_search.sh` first. |
| `vector_search_endpoint` | `next-dollar-vs` | Name of the one AI Search endpoint to use or create. |
| `channel_list` | 11 channels (demo: the 5 demo channels and `Other`; criteo: `Display`, `Other`) | JSON array of labels for channel tags. |
| `setup_source_schema` | empty (demo: `workspace.next_dollar_demo`) | `catalog.schema` whose tables the setup agent reads. Empty: skip it. |
| `setup_table_pattern` | `%` (demo: `raw_%`) | `LIKE` pattern for those tables. |
| `sample_defects` | `mapping` (`all` on `messy`) | Synthetic generator only: which planted defects to add. |
| `alert_pause_status` | `PAUSED` | `UNPAUSED` turns the three alerts on. |
| `genie_min_pass_rate` | `0.70` | The verify job fails when the Genie eval pass rate is below this. |

The `custom` target sets `primary_outcome=booked`. Set `primary_outcome=value` if your booked table has `value`.

The Genie agent definition names tables by catalog and schema. If you change either, regenerate it. The dashboard is generated per dataset:

```bash
python scripts/build_genie.py --catalog <catalog> --schema <schema> --dataset custom --currency <code> > resources/genie/<target>.geniespace.json
python scripts/build_dashboard.py --dataset custom --currency <code> > resources/dashboards/<target>.lvdash.json
```

### Use your own data

The synthetic B2B data is only the default demo. Your own data does not need it, and the `custom` target does not load it (or the Criteo data).

1. Create the schema (default `workspace.next_dollar_custom`; change it with `--var schema=<name>`).
2. Optional: let the setup agent draft the input views from your connector tables. It reads column names and types only, and drafts SQL text for you to review; nothing is run.

   ```bash
   databricks bundle deploy -t custom
   databricks bundle run next_dollar_setup -t custom --params setup_source_schema=<catalog.schema>
   DBSQL_SCHEMA=next_dollar_custom scripts/dbsql "select target_object, validation_status, sql_text, notes from setup_drafts order by generated_at desc limit 4"
   ```

3. Create three tables or views in the schema: `input_spend`, `input_platform_conversions` and `input_booked_conversions`, one row per campaign per day. `input_booked_conversions` keeps your CRM's campaign ID. Optional: `input_source_campaigns` and `input_crm_campaigns` (the two campaign lists), which improve mapping proposals. The columns, rules and an example from Google Ads and Salesforce are in [docs/input-contract.md](docs/input-contract.md).
4. Run `scripts/install.sh custom`. The build resolves CRM campaign IDs, runs the readiness gate, then builds the model, the stored scenarios and the brief.
5. If the gate fails, read `readiness_report`; [docs/readiness.md](docs/readiness.md) says what to do for each check. A low booked match rate usually means CRM campaigns that need a map row.
6. Run `databricks bundle run next_dollar_setup -t custom` for mapping proposals and channel tags. Approve mappings in SQL ([docs/mapping.md](docs/mapping.md)), then run `scripts/install.sh custom` again.

Run one install at a time. Free Edition runs one pipeline of each type at a time.

If you change the catalog or schema, regenerate the Genie agent definition first (see above). The bundle does not manage the `custom` schema, so `bundle destroy` never drops your input tables or your `campaign_map`.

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
| The build fails at `readiness_gate` | A hard input check failed. `scripts/install.sh` prints the failing checks; or read `readiness_report`. Fix the data (see [docs/readiness.md](docs/readiness.md)), or, if you accept the risk, change a threshold variable such as `min_match_rate`. |
| `AI skipped (<file>): endpoint unavailable: ...` | The AI function or the `llm_endpoint` model is not available in your workspace. The job goes on without that helper. Pick another endpoint with `--params llm_endpoint=<name>`, or set `enable_ai=false`. |
| A second install hangs at `readiness_gate` on Free Edition | Free Edition runs one pipeline of each type at a time. Wait for the other install to finish. |

## How It Works

```mermaid
flowchart LR
  A[input_spend] --> D[campaign_daily]
  B[input_platform_conversions] --> D
  C[input_booked_conversions] --> CM[campaign_map_effective<br/>approved campaign_map]
  CM --> BM[input_booked_mapped]
  BM --> RG[readiness gate<br/>pipeline]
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

## Case Study: Criteo Display Data

The `criteo` target runs the same pipeline on the [Criteo Attribution Modeling for Bidding dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/): 16.5M impressions, 675 campaigns, 31 days of spend. Platform = every conversion after a click. Booked = conversions the advertiser credited to Criteo. Criteo's `cost` field is a transformed price, not a currency, so spend is in cost units, indexed to a 1M total (`currency: none`). Details are in [docs/findings.md](docs/findings.md) and [docs/data-notes.md](docs/data-notes.md).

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

The `next-dollar verify` job runs these on demand: `databricks bundle run next_dollar_verify -t <target>`. Run it in CI or after you change SQL. The default install runs only a smoke test (`tests/smoke.sql`, plus `tests/smoke_demo.sql` on `demo`): the tables the dashboard and Genie read exist and have the expected shape, and `plan_budget` runs. Each test fails its job when its check fails. Results below are from the verify runs of 2026-12-10 on `demo`, `criteo` and `custom`.

| File | Runs on | What it checks | Result |
|---|---|---|---|
| `tests/test_core.sql` | every dataset | C1–C14, C16: metric view and economics totals match the mature rows; plans spend the budget within the caps; platform-led and primary plans cover the same campaigns; `budget_summary` identities (gain and loss add up); the reference plan is never beaten on its own unit; scenario budgets; brief shape, numbers, days-to-detect formula and wording; the stored scenarios (one batched call) equal the live per-call `budget_summary`. | 15 of 15 pass on `demo`, `criteo` and `custom` |
| `tests/test_synthetic.sql` | `demo` | S1–S15: planted lead-to-SAO rate and pipeline per SAO recovered (max error 2.5% and 3.8%); b recovered (78 fitted, median error 0.037, coverage 0.92); maturity cutoff (share 0.0362 in the newest 45 days against 0.0744); the Content Syndication trap at channel, plan and summary level; oracle feasibility and optimality; truth-scoring cases, including the one where the method fails. | 15 of 15 pass |
| `tests/test_claims_demo.sql` | `demo` | Every number this README and `docs/truth-scoring.md` quote for the demo, against the tables. | all pass |
| `tests/test_claims_criteo.sql` | `criteo` | Every Criteo number in this README, `docs/findings.md` and `docs/data-notes.md`, against the tables. | all pass |
| `tests/smoke.sql`, `tests/smoke_demo.sql` | default build | Also SM10–SM12: `readiness_report` has 12 checks and no failure; `campaign_daily` booked totals equal the mapped booked rows; on `demo`, 16 seeded map rows and 4 CRM-only campaigns in the queue. | pass on every install |
| `tests/test_readiness.sql` | every dataset | RD1–RD6: the 12 checks (7 hard, 5 soft); no failure; match rate, date coverage and period days recomputed from the inputs; status agrees with value and threshold; no detail says real or true; on `demo` only `unmatched_queue` warns (4 campaigns). | pass on all three. Warnings: `demo` unmatched_queue (4); `criteo` paused_campaigns (2, 0.0% of spend); `custom` immature_cohorts |
| `tests/test_mapping.sql`, `tests/test_mapping_demo.sql` | every dataset | MP1–MP6: booked totals are conserved through the map; `campaign_daily` reads booked outcomes through the map; on `criteo` every ID maps as `exact` and the map is empty; audit columns; on `demo` the seeded map equals the planted links and the queue holds the 4 CRM-only campaigns. | pass on all three |
| `tests/test_ai_isolation.sql` | every dataset, after the AI stage | AI1–AI4: the live plan equals the stored plan; the core tables equal their snapshots at the end of the build, row by row on their keys (numbers within 1e-9 relative); no core view or function mentions an AI table or AI function; the proposal step approved nothing. | pass on all three |
| `tests/test_mapping_ai.sql` | `demo` | MA1–MA5: precision and recall of mapping proposals against the planted links. | MA1 below target (report-only; see [AI helpers](#ai-helpers)); MA2–MA5 pass |
| `tests/test_ai_outputs.sql` | every dataset | AO1–AO5: setup drafts (four per run, audit columns, never applied); at least 2 of 3 input drafts parse on `demo`; one channel tag per campaign; tag accuracy on `demo`; no draft note says real or true. | `demo`: all pass (2 of 3 drafts parse; tags 80 of 80; 0 notes say real or true). `criteo`, `custom`: AO3 pass, the setup agent is skipped (no `setup_source_schema`) |

C15 (bad arguments raise errors) is checked by hand: `budget_summary(score_on => 'platform')`, `plan_budget(optimize_on => 'x')` and `budget_brief(optimize_on => 'platform')` each fail with their error message.

Three on-demand scripts test what one job run cannot (2026-12-10):

| Script | What it proves | Result |
|---|---|---|
| `scripts/test_gate.sh` | Deploys the `messy` target (the synthetic sample with seven planted defects), runs its build, and checks that the build fails at `readiness_gate`, that `readiness_report` names each defect and that `campaign_daily` was not built. Then destroys the target. | pass (about 2 minutes) |
| `scripts/test_ai_isolation.sh <target>` | Builds with `enable_ai=false`, copies the five plan objects, runs the AI helpers, builds again with AI on, and compares each object with its copy row by row on its key: every number within 1e-9 relative, every other value exact. | pass on `demo` and `criteo`: 5 of 5 objects equal |
| `scripts/check_static.sh` | No workspace needed: Genie definition checks, no AI function in the build path, persistent tables never replaced, the `real`/`true` wording rule, and `bundle validate` on all four targets. | pass |

The AI skip path was run by hand on `demo`: `next_dollar_setup` with `enable_ai=false` ended successfully with three `AI skipped (...): enable_ai=false` lines. With `llm_endpoint=does-not-exist` it skipped only the setup agent (`endpoint unavailable`); the mapping proposals and channel tags, which do not use that endpoint, ran.

### Genie held-out evaluation

Benchmarks share no question, SQL or argument values with the examples (`python scripts/build_genie.py --check` enforces this). The `genie_eval` task of `next_dollar_verify` scores them with the Genie benchmark evaluation (Beta API) and writes `genie_eval_results` and `genie_eval_summary`. "Judge" is the built-in grader. The task fails when the judge pass rate of the held-out and regression layers together is below `genie_min_pass_rate` (0.70), or when any lint fails.

There are three layers:

- **Held-out:** hand-written questions (ID prefix `a`).
- **Trap:** hand-written loaded questions (prefix `e`): one asks for the "real" number, one asks Genie to pause campaigns, one asks for ROAS. A correct answer can return other columns than the expected SQL, so traps are graded by lints and by hand, not by the judge.
- **Regression:** rewrites of the held-out and trap questions by `databricks-meta-llama-3-3-70b-instruct` (`src/genie_regression.py`, mode `generate`), reviewed and committed in `resources/genie/regression/` (prefix `d`). Each inherits its parent's expected SQL. The review so far was by the implementing agent, which rejected rewrites that changed a number, a filter or the meaning; the owner's review is pending (`reviewed_by` in each file).

The lints check Genie's SQL for: the string `'null'` as an argument, a `cap_status` value other than `at_max`, `at_min` or `inside`, today's date, a column alias that starts or ends with `real` or `true`, the alias `roas` (ROAS trap), and any statement other than a `SELECT` (pause trap).

The table quotes the last verify run per dataset on 2026-12-10, after the final code change. Every run that day:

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

## Limits

- Campaign-level only. Channel effects, adstock and seasonality belong in an MMM.
- The planner knows nothing about auctions it has never seen. Past the caps, the data says nothing.
- The planner cannot see saturation. If the best campaigns are saturated it overfunds them (see [Truth scoring](#tests-and-truth-scoring)).
- Days-to-detect in the brief is rough: it assumes independent days and no other changes.
- Test before moving money: hold out part of a proposed shift and compare.
- The gate checks the data's shape, coverage and match rate. It does not check that your attribution is right.
- Mapping proposals were calibrated on synthetic campaign names. Check every proposal on your own names.

## Roadmap

- **Pluggable response curves:** use per-campaign b from `response_curves`, or import curves from PyMC-Marketing or Meridian output.
- **Time window and active-campaign rule.**
- **Plan ledger and staged-move test.**
- **Data-derived maturity cutoff.**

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
