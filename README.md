# Next Dollar: Budget Decisions on Databricks

Next Dollar checks that your ad spend and CRM data are fit to plan on, reconciles what ad platforms report with your own books, and plans where the next dollar of budget should go.
It is for analytics engineers who support a marketing team on Databricks.

![The dashboard on the demo data](docs/screenshots/dashboard.png)

## Try it in 3 steps

```bash
git clone https://github.com/proofofreach/next-dollar.git && cd next-dollar
databricks auth login --host https://<your-workspace-url>
scripts/install.sh demo
```

The install takes 117 seconds on Free Edition (median of three runs, warm warehouse, 2026-12-11).
Open the Start here link that the script prints.

## Your own data in 3 steps

1. Run `scripts/install.sh custom --schema <name>`.
2. Open Start here and point it at your tables.
3. Tick the mapping proposals and build.

You need the [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) v1.30 or later, `jq` and Python 3, and a workspace with Unity Catalog and serverless compute. Free Edition works; Databricks does not allow commercial use of it.

## What you get

- **A readiness gate.** Twelve input checks run before the model. A failed hard check stops the build and names every failed check, with the next step ([readiness.md](docs/readiness.md)).
- **A campaign map.** Booked outcomes join to spend only through approved links. The Start here notebook proposes links; you tick the right ones ([mapping.md](docs/mapping.md)).
- **A planner and a brief.** `plan_budget`, `budget_summary` and `budget_brief` answer budget what-ifs on your books' numbers, from SQL, the dashboard or the Genie agent ([how-it-works.md](docs/how-it-works.md)).
- **A value loop.** Accept a plan, move half of it, and later builds read how booked conversions responded, with an interval ([value-loop.md](docs/value-loop.md)).
- **Monitoring with one command.** `scripts/monitor.sh on demo` turns on three SQL alerts and a daily build ([monitoring.md](docs/monitoring.md)).

## What it does not do

- It does not measure incrementality. Booked outcomes are your own attribution.
- The planner assumes one response curve for every campaign. It cannot see saturation, and it loses money when the best campaigns are the most saturated ([truth scoring](docs/how-it-works.md#truth-scoring-synthetic-data)).
- The value loop measures how booked conversions responded. It does not improve the plan: in the simulation the staged loop still lost money where the method fails ([value-loop.md](docs/value-loop.md#simulation)).
- At low volume the loop cannot read: at about 3.5 booked conversions per campaign per 28 days, no simulated test was readable.
- Mapping proposals were calibrated on synthetic campaign names. Check every link.

## The three values

| Value | Default | Set it with |
|---|---|---|
| `catalog` | `workspace`, else `main` | `--catalog` |
| `schema` | `next_dollar_demo`, `next_dollar` (criteo) or `next_dollar_custom` | `--schema` |
| `warehouse_id` | "Serverless Starter Warehouse", else the first serverless warehouse | `--warehouse` |

The script saves them in `.databricks/bundle/<target>/variable-overrides.json`, so later `databricks bundle` commands need no `--var` (one exception: [configuration.md](docs/configuration.md)). Everything else is optional: [configuration.md](docs/configuration.md).

## Install output

The measured output of `scripts/install.sh demo` on 2026-12-11 (links shortened):

```text
Workspace https://<workspace> as <you> (profile next-dollar), target demo
Catalog workspace, schema next_dollar_demo, warehouse <warehouse-id> (saved in .databricks/bundle/demo/variable-overrides.json)
=== deploy (demo) at 1s ===
=== build (demo) at 5s: load inputs, campaign map, readiness gate, model, planner, brief, smoke test ===
Run: …
  load_inputs: SUCCESS (17 s)
  mapping: SUCCESS (9 s)
  readiness_gate: SUCCESS (12 s)
  gold: SUCCESS (9 s)
  metric_view: SUCCESS (2 s)
  planner: SUCCESS (6 s)
  value_loop: SUCCESS (7 s)
  brief: SUCCESS (3 s)
  scenarios: SUCCESS (17 s)
  response_fit: SUCCESS (3 s)
  smoke_test: SUCCESS (3 s)
  truth_scoring: SUCCESS (11 s)
=== input checks: 1 warn, 11 pass ===
WARN unmatched_queue: 4 CRM campaigns have booked sales-accepted opportunities but no mapped ad campaign. Map them in campaign_map or mark them not_paid. See unmatched_campaigns. Next step: Tick the mapping proposals in step 4 of the Start here notebook, or mark the campaigns not paid.
=== done in 117s ===
Start here: https://<workspace>/#workspace/Users/<you>/.bundle/next-dollar/demo/files/00_start_here
Dashboard: https://<workspace>/dashboardsv3/…/published
Genie agent: https://<workspace>/genie/rooms/…
Job next_dollar_build: https://<workspace>/jobs/…
Job next_dollar_setup: https://<workspace>/jobs/…
Job next_dollar_simulate: https://<workspace>/jobs/…
Job next_dollar_verify: https://<workspace>/jobs/…
Full test suite (optional): databricks bundle run next_dollar_verify -t demo
```

## Remove it

```bash
databricks bundle destroy -t demo
```

This removes what the bundle created. The `criteo` and `custom` schemas are not bundle-managed: your input tables, `campaign_map` and the plan ledger stay. Drop the schema yourself if you want the data gone.

## More

- [How it works](docs/how-it-works.md): the model, the Databricks features, the Criteo case study and truth scoring.
- [Tests](docs/tests.md): the verify job, the on-demand test scripts and the Genie evaluation.
- [Input contract](docs/input-contract.md), [readiness](docs/readiness.md), [mapping](docs/mapping.md), [value loop](docs/value-loop.md), [monitoring](docs/monitoring.md), [AI features](docs/ai-features.md), [configuration](docs/configuration.md).

## License

Code: [Apache-2.0](LICENSE). The synthetic sample is generated by this repo (Apache-2.0). The Criteo Attribution Modeling for Bidding dataset (case study only; not included) is CC BY-NC-SA 4.0 (Criteo AI Lab; Diemert, Meynet, Galland and Lefortier, AdKDD 2017, [arXiv:1707.06409](https://arxiv.org/abs/1707.06409)); tables and findings derived from it are shared under the same license.

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators.

## Disclaimer

This is an independent project, provided **as-is** for illustrative and educational purposes. It is not an official Databricks product, is not affiliated with or endorsed by Databricks or Criteo, and is not covered by any support or warranty. Review, test and adapt it before using it for budget decisions. The cost of running it in your workspace is your responsibility.
