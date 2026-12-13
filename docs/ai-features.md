# AI helpers

Four helpers use Databricks AI Functions. Each writes a **proposal** to its own table, with the model name and a timestamp. No model output sets a budget, a curve or a plan number. A person approves a proposal before it counts.

The helpers run only in the `next_dollar_setup` job, in the first task of `next_dollar_verify` (stage `verify_ai`, which first takes the build snapshots of the AI isolation proof, `src/tests/00_snapshot.sql`), and in step 4 of the Company setup notebook (`ai_similarity` only, for mapping proposals), never in the build (`scripts/check_static.sh` checks the build files for AI calls). Turn all of them off with `enable_ai=false`; the install and every plan work without them. Tests check that plans are the same with AI on and off (`scripts/test_ai_isolation.sh`, tests AI1 to AI4). They join each core table with its other copy on its key and compare every number within 1e-9 relative and every other value exactly. A hash would not do: on Criteo two builds of the same data differ by up to 1e-13, because the order in which doubles are summed changes when the silver tables are rebuilt.

AI Functions run inference on Databricks-managed infrastructure, billed in addition to the query's compute (P17, [AI Functions](https://docs.databricks.com/aws/en/large-language-models/ai-functions)). The models behind `ai_similarity` and `ai_classify` are chosen by Databricks and can change. Campaign names can hold client or product names; they are sent to these functions.

## What data leaves the query

| Helper | Sent to the model | Not sent |
|---|---|---|
| Mapping proposals | Campaign names, UTM campaign strings, channel, CRM campaign type | Spend, outcomes, any row-level data |
| Channel tags | Campaign names | everything else |
| Setup agent | Table names, column names, data types | Rows and values |
| Genie regression questions | The benchmark questions in this repo | Customer data |

## When an endpoint is unavailable

The runner (`src/nd_runner.py`, imported by `src/run_sql.py` and the Company setup notebook) checks three things before each AI file: `enable_ai` is `true`, the file's input tables exist, and a one-line probe call to the function succeeds. If one fails, it prints `AI skipped (<file>): <reason>`, adds a row to `ai_run_log`, and goes on. A skip never fails the job. An error inside an AI file after a successful probe fails the job: it is a bug, not an outage. Tests that read an AI table report `skipped` with the same reason.

`ai_run_log` has one row per AI stage run or skip: time, stage, status (`ok` or `skipped`), reason, model and rows written.

## Mapping proposals

- **What:** proposes a link from each unmatched CRM campaign to an ad-platform campaign, with a confidence. Details and measured precision and recall: [mapping.md](mapping.md). **Experimental**: it missed its recall target on the synthetic names.
- **Function:** `ai_similarity(crm_text, source_text)`, once per candidate pair (P11, [ai_similarity](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_similarity); Public Preview; tuned for English).
- **Output:** `campaign_map_proposals` (`model = 'ai_similarity (Databricks-managed model)'`, `proposed_at`).
- **Apply:** a person inserts reviewed rows into `campaign_map` ([mapping.md](mapping.md#approve-proposals)).
- **Off:** `enable_ai=false` leaves the lexical proposals (no AI).

## Channel tags

- **What:** proposes a marketing channel per spend campaign from its name, for teams whose channel field is free text.
- **Function:** `ai_classify(campaign_name, channel_list, map('version', '2.1', ...))`, labels from the `channel_list` variable (P12, [ai_classify](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_classify)).
- **Output:** `channel_tags` (`proposed_channel`, `confidence`, `model = 'ai_classify v2.1'`, `tagged_at`). Nothing reads it.
- **Measured on the demo (2026-12-09):** 80 of 80 campaigns tagged with their planted channel (test AO4). The demo names start with the channel, so this is an easy case.
- **Apply:** use the tags in your own `input_spend` view:

```sql
-- in your own input_spend view
select s.campaign_id, coalesce(t.proposed_channel, 'Other') as channel, s.date, s.spend
from my_spend s left join next_dollar.channel_tags t using (campaign_id);
```

This makes `channel` depend on a model's output. Re-check the tags before each use, or copy them to a table you control.

## Setup agent

- **What:** reads the column metadata of the tables in `setup_source_schema` that match `setup_table_pattern`, and drafts one `SELECT` for each `input_*` view and one for `campaign_map`, with notes on its assumptions.
- **Function:** one `ai_query` call per run on `llm_endpoint` (default `databricks-meta-llama-3-3-70b-instruct`), temperature 0, at most 1,500 output tokens, structured JSON output (P13, [ai_query](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_query); P14, [supported models](https://docs.databricks.com/aws/en/machine-learning/foundation-model-apis/supported-models)).
- **Output:** `setup_drafts`, append-only: four rows per run with `sql_text`, `notes`, `model`, `generated_at` and `validation_status`.
- **Retry** — A long mapping query can truncate the JSON response. On invalid JSON, the runner retries once with only the three input views. Both attempts stay in `setup_drafts`. The retry leaves `campaign_map` empty with a note to review links separately. If the retry also returns invalid JSON, the stage logs a failure and stops.
- **Validation, plan only:** the runner never runs a draft. It rejects any draft that is not a single `SELECT` (or `WITH`), or that names a statement keyword (`insert`, `create`, `drop`, ...). It plans the rest with `EXPLAIN` and `DESCRIBE QUERY`, which read no rows and create nothing, and records `parses`, `parse_error` or missing contract columns.
- **Measured on the demo (2026-12-09, same result on 2026-12-10):** the drafts for `input_spend` and `input_booked_conversions` parsed. The `input_platform_conversions` draft came back empty, and the `campaign_map` draft named a column that does not exist (`parse_error`). Run by hand, the drafted `input_spend` query returned the same total spend as `input_spend`.
- **Apply:** a person reads the drafts, fixes them and creates the views. `applied_by` and `applied_at` are for that person to fill.

### Custom-install flow

```bash
databricks bundle deploy -t custom
databricks bundle run next_dollar_setup -t custom --params setup_source_schema=<catalog.schema>
scripts/dbsql "select target_object, validation_status, sql_text, notes from setup_drafts order by generated_at desc limit 4"
# Read the drafts. Fix them. Create the three views yourself. Then:
scripts/install.sh custom     # the readiness gate checks what you applied
databricks bundle run next_dollar_setup -t custom   # mapping proposals and channel tags, now that inputs exist
```

Set `DBSQL_SCHEMA=next_dollar_custom` for `scripts/dbsql`.

## Genie regression questions

- **What:** `src/genie_regression.py` in `generate` mode asks `llm_endpoint` for three rewrites of each held-out benchmark and trap question. A person keeps one rewrite per benchmark and two per trap question, and commits them to `resources/genie/regression/<dataset>.json` with the model and reviewer. Each inherits its parent's expected SQL; no model writes an answer.
- **Output:** `genie_regression_proposals`, then the committed file.
- **Run:** by hand, not in any job.

## Prompt injection

Campaign names and column names reach the models. A name could carry text that tries to steer the model. The mitigations: drafts are text and are never run; any draft with a statement keyword is rejected; proposals and tags are never applied by code (unless you set `map_auto_approve_threshold`); a person reviews each output.
