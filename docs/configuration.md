# Configuration

## The three values

| Value | How it is set |
|---|---|
| `catalog` | `--catalog`; else the saved value; else `workspace` if it exists; else `main` if it exists; else the script stops and asks for `--catalog`. |
| `schema` | `--schema`; else the saved value; else the target default (`next_dollar_demo`, `next_dollar`, `next_dollar_custom`). `scripts/install.sh` creates it for `custom` and `criteo`. |
| `warehouse_id` | `--warehouse`; else the saved value; else the warehouse named "Serverless Starter Warehouse"; else the first serverless warehouse. |

`scripts/install.sh` saves the three values in `.databricks/bundle/<target>/variable-overrides.json`. Later `databricks bundle run`, `bundle summary` and `bundle destroy` read the file, so they need no `--var` ([bundle variables](https://docs.databricks.com/aws/en/dev-tools/bundles/variables)). The file is not in git.

One exception: `warehouse_id` has a `lookup` by name ("Serverless Starter Warehouse"). The CLI resolves the lookup before it reads the file, and fails when no warehouse has that name. `scripts/install.sh` and `scripts/monitor.sh` handle this. For your own `databricks bundle` commands on such a workspace, run `export BUNDLE_VAR_warehouse_id=<id>` first, or add `--var warehouse_id=<id>`.

The Genie agent and the dashboard name your catalog and schema. They are build output: `scripts/generate.sh <target>` writes `resources/generated/<target>.geniespace.json` and `<target>.lvdash.json` from the saved values. `scripts/install.sh` runs it before each deploy. Run it yourself before a plain `databricks bundle deploy`. When a build resolves `primary_outcome = auto` to another value than the deployed dashboard layout, `scripts/install.sh` regenerates and deploys again.

## All variables

Set these in `databricks.yml`, or pass `--var name=value` to `scripts/install.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `catalog` | `workspace` | Catalog for everything. |
| `schema` | `next_dollar_demo` | Schema for everything. |
| `dataset` | `demo` | `demo` (synthetic), `criteo` (case study) or `custom` (your own input tables). Set by the target (`-t demo`, `-t criteo`, `-t custom`), which also picks the load task. |
| `primary_outcome` | `value` (`booked` on `criteo`, `auto` on `custom`) | What plans optimize and score on by default: `value` (booked value), `booked` (booked conversions) or `auto` (value when mapped booked value is above 0, else booked). |
| `maturity_days` | `45` (`0` on `criteo`, `auto` on `custom`) | Newest days left out of economics and plans, because booked outcomes are not complete yet. `auto` scans eight cutoffs ([readiness.md](readiness.md)). |
| `platform_label` | `leads` | Word for the platform count in brief text. |
| `booked_label` | `sales-accepted opportunities` | Word for the booked count in brief text. |
| `value_label` | `pipeline value` | Word for booked value in brief text. |
| `currency` | `USD` (`none` on `criteo`) | ISO 4217 code of spend and booked value, or `none` for unitless cost. All inputs must use one currency; nothing is converted. It sets the money format in the brief, the dashboard and the Genie agent. |
| `warehouse_id` | detected | SQL warehouse for the build job, the alerts, the dashboard and the Genie agent. `scripts/install.sh` looks up "Serverless Starter Warehouse", else takes the first serverless warehouse. |
| `min_match_rate` | `0.80` | Hard check: share of booked outcome that maps to a spend campaign. |
| `min_date_coverage` | `0.90` | Hard check: share of days in the spend range that have spend. |
| `min_period_days` | `28` | Hard check: minimum mature window in days. |
| `tieout_tolerance` | `0.02` | Hard check: allowed relative gap against the CRM reference in `readiness_reference`, when you supply one. |
| `map_review_threshold` | `0.60` | Mapping proposals below this confidence are stored but not suggested. |
| `map_auto_approve_threshold` | empty | Empty: nothing is approved without a person. A number between 0.5 and 1 lets the proposal step approve top proposals at or above it. See [mapping.md](mapping.md). |
| `enable_ai` | `true` | `false` skips every AI step. |
| `llm_endpoint` | `databricks-meta-llama-3-3-70b-instruct` | Chat model for `ai_query` (setup agent, Genie regression questions). |
| `embedding_endpoint` | `databricks-gte-large-en` | Embedding model for the optional Vector Search index ([mapping.md](mapping.md)). |
| `enable_vector_search` | `false` | `true` adds Vector Search candidates to the mapping proposals. Run `scripts/setup_vector_search.sh` first. |
| `vector_search_endpoint` | `next-dollar-vs` | Name of the one AI Search endpoint to use or create. |
| `channel_list` | 11 channels (demo: the 5 demo channels and `Other`; criteo: `Display`, `Other`) | JSON array of labels for channel tags. |
| `setup_source_schema` | empty (demo: `workspace.next_dollar_demo`) | `catalog.schema` whose tables the setup agent reads. Empty: skip it. |
| `setup_table_pattern` | `%` (demo: `raw_%`) | `LIKE` pattern for those tables. |
| `sample_defects` | `mapping` (`all` on `messy`) | Synthetic generator only: which planted defects to add. `loop` and `loop_flat` are for `scripts/test_loop.sh`. |
| `alert_pause_status` | `PAUSED` | `UNPAUSED` turns the three alerts on. Set it with `scripts/monitor.sh`. |
| `build_pause_status` | `PAUSED` | `UNPAUSED` turns the daily build (06:00 UTC) on. Set it with `scripts/monitor.sh`. |
| `genie_min_pass_rate` | `0.70` | The verify job fails when the Genie eval pass rate is below this. |

The three `premium_*` variables are reserved names. They do nothing today.

## Test beside an existing deployment

From a fresh checkout, run `scripts/install.sh demo --instance preview`. This installs into `next_dollar_demo_preview` and names the jobs, dashboard, alerts and Genie space with `demo--preview`. Use a unique lowercase name with up to 24 letters, digits or underscores, starting with a letter. The suffix also applies to an explicit schema name. Use the same name to update that instance.

The installer saves the instance in the checkout's local bundle settings. Run subsequent bundle commands in that checkout. To use a different instance or the original deployment, use a separate checkout. An install without an instance in a new checkout uses the original deployment path.

If the CLI reports remote dashboard edits, preserve the remote version and compare it with your generated dashboard before updating the original. An isolated install leaves the existing dashboard alone.
