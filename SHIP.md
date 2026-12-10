# SHIP.md

Production-readiness ledger, maintained by the `ship-readiness` skill.
Item IDs refer to `~/.claude/skills/ship-readiness/references/checklist.md`.

**Verdict:** READY for the `llm` event in a private repo, with L2 blocked on the owner (no `fail` items) · **Last run:** 2026-12-10 · **Event:** `llm` (adding LLM calls: AI Functions in the setup and verify jobs)

## Facts

| Fact | Value | Source |
|---|---|---|
| Public URL | None. A Databricks bundle installed into the user's own workspace. | `databricks.yml` |
| Takes payments | No | `detect.sh` 2026-12-10 |
| Calls LLMs | Yes: `ai_similarity`, `ai_classify`, `ai_query` (Databricks AI Functions) in the setup and verify jobs only | `src/run_sql.py`, `docs/ai-features.md` |
| Sends email | No (alerts are paused and have no subscriber) | `databricks.yml` alerts |
| Stores personal data | No. Synthetic data and the public Criteo dataset only. | PRD rule; `src/sample`, `src/criteo` |
| Repo visibility | PRIVATE (`proofofreach/next-dollar`) | `detect.sh` 2026-12-10 |

## Triggered tiers

T1-llm. Not triggered: `first-public` (no URL a stranger can reach; the repo is private), `repo-public` (still private, no outside collaborator), payments, email, data.

## Items

| ID | Status | Evidence / reason | Date |
|---|---|---|---|
| L1 spend caps | pass | Calls are bounded per run, not per user: lexical candidates ≤ 5 per CRM ID and a hard stop above 20,000 pairs for `ai_similarity` (`src/mapping/21_propose_ai.sql`), above 5,000,000 lexical pairs (`20_propose_lexical.sql`); one `ai_query` per setup run, a second only when the first returns cut-off JSON, `max_tokens` 1500 (`src/setup/10_draft_views.sql`, `src/run_sql.py`); `max_tokens` 400 per Genie parent (`src/genie_regression.py`). Jobs run only on demand; nothing is scheduled. Calls per demo run: 100 `ai_similarity` (candidate pairs), 80 `ai_classify` (campaigns), 1 `ai_query` (setup), 3 probes; Genie generate (by hand): 19 `ai_query` on demo, 14 on criteo. Criteo setup run: 675 `ai_classify`. | 2026-12-10 |
| L2 billing alert | blocked | Needs the owner: a budget alert in the Databricks account console. Free Edition also has a daily quota (P6). Measured cost, from `system.billing.usage` on 2026-12-10: on 2026-12-09, a day of development runs (several setup and verify jobs plus Genie generation), AI Functions used 8.90 DBU and model serving 0.46 DBU. That is the whole day, not one run. Who pays: the workspace owner, in addition to query compute (P17). | 2026-12-10 |
| L3 prompt injection | pass | Model output never triggers an action. Drafted SQL is never run: the runner only plans it with `EXPLAIN`/`DESCRIBE QUERY`, after rejecting anything that is not a single `SELECT`/`WITH` or that names a statement keyword (`src/run_sql.py`, `validate_drafts`, `UNSAFE`). Proposals and tags are written to their own tables and read by nothing downstream (test AI3; `scripts/check_static.sh` check 2). Injection through campaign or column names can at most change proposal text, which a person reviews. | 2026-12-10 |
| L4 human approval | pass | No proposal is applied by code: `campaign_map` rows come only from a person's `insert` (docs/mapping.md), or from `22_auto_approve.sql` when the owner sets `map_auto_approve_threshold` (empty by default; rows marked `auto:`; the gate warns, check `auto_approved_mappings`). Tests MP4 and AI4 fail on any auto row while the variable is empty. `setup_drafts.applied_by` is never written by code (AO1). | 2026-12-10 |
| L5 sensitive data | pass | Data-flow table in `docs/ai-features.md`: mapping sends campaign names, UTM strings, channel and CRM type; tags send campaign names; the setup agent sends table names, column names and types (no rows, no values); Genie generation sends the repo's benchmark questions. Doc warns that campaign names can hold client or product names. No regulated data in this project. | 2026-12-10 |
| L6 outages | pass | AI guard in `src/run_sql.py` (`ai_ready`): `enable_ai`, preconditions, and a probe call; on failure it prints `AI skipped (...)`, logs `ai_run_log`, and goes on without failing the job. Runbook step 8 on 2026-12-10: `enable_ai=false` gave three skip lines; `llm_endpoint=does-not-exist` skipped only the setup agent; both jobs ended SUCCESS. `ai_query` uses `failOnError => false`. A cut-off JSON answer (the model looped to `max_tokens` once on 2026-12-10) gets one retry. | 2026-12-10 |
| L7 model IDs as config | pass | `llm_endpoint` and `embedding_endpoint` are bundle variables (`databricks.yml`); defaults `databricks-meta-llama-3-3-70b-instruct`, `databricks-gte-large-en`. `ai_similarity` and `ai_classify` use Databricks-managed models that Databricks chooses and can change; `ai_similarity` is Public Preview (P11). Deprecation plan: change the variable; the verify job re-runs MA1–MA5 and AO1–AO5 on each run, with the date. Model license: see the notes on each function's docs page (P11–P14). | 2026-12-10 |
| L8 evals | pass | `src/tests/test_mapping_ai.sql` (MA1–MA5: precision and recall against planted links), `src/tests/test_ai_outputs.sql` (AO1–AO5), the Genie eval in `next_dollar_verify` (`src/genie_regression.py`, held-out, trap and regression layers, lints). MA1 is below target and report-only; AI mapping is labeled experimental (docs/mapping.md). | 2026-12-10 |
| L9 logs | pass | `ai_run_log` (stage, status, reason, model, rows); every output table keeps the model name and a timestamp; `setup_agent_raw` keeps the last raw response; `setup_drafts` is append-only. Retention: tables in the user's own schema; no prompt holds personal data. | 2026-12-10 |
| L10 rendering | n/a | No app renders model output. Outputs are table rows read in SQL. Revisit if the reserved `premium_app` is built. | 2026-12-10 |
| AI isolation | pass | Plans are the same with AI off and on: `scripts/test_ai_isolation.sh demo` and `criteo` on 2026-12-10, 5 of 5 objects equal row by row on their keys (numbers within 1e-9 relative, other values exact). AI1–AI4 pass on demo, criteo and custom. `scripts/check_static.sh` exits 0. | 2026-12-10 |
| Repo exposure (R) | n/a | Repo is PRIVATE; no outside collaborator. Revisit before it goes public. `scan-repo.sh`: no secrets in tracked files, no tracked env files, no CI. | 2026-12-10 |

L6 evidence: `next_dollar_setup -t demo` with `enable_ai=false` and with `llm_endpoint=does-not-exist` (2026-12-10); results in the README Tests section. `scan-repo.sh` (2026-12-10): no secrets in tracked files, no tracked env files, no CI.

## Accepted risks

| ID | Accepted by | Reason | Revisit when |
|---|---|---|---|
| L2 | not yet accepted: owner decision pending | Free Edition workspace, on-demand jobs only, bounded calls per run (L1). | Before any paid workspace runs the setup or verify job on a schedule. |
