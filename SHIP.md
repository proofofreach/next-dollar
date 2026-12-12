# SHIP.md

Production-readiness ledger, maintained by the `ship-readiness` skill.
Item IDs refer to `~/.claude/skills/ship-readiness/references/checklist.md`.

**Verdict:** READY for the `email` and `data` events in a private repo, with L2 blocked on the owner (no `fail` items) · **Last run:** 2026-12-11 · **Events:** `email` (monitoring sends alert email to the installer), `data` (plan ledger stores the installer's login); earlier: `llm` (2026-12-10)

## Facts

| Fact | Value | Source |
|---|---|---|
| Public URL | None. A Databricks bundle installed into the user's own workspace. | `databricks.yml` |
| Takes payments | No | `detect.sh` 2026-12-10 |
| Calls LLMs | Yes: `ai_similarity`, `ai_classify`, `ai_query` (Databricks AI Functions) in the setup and verify jobs only | `src/run_sql.py`, `docs/ai-features.md` |
| Sends email | Yes, when the installer turns monitoring on (`scripts/monitor.sh on`). Databricks sends alert notifications to the installing user. Off by default. | `databricks.yml` alerts, `scripts/monitor.sh` |
| Stores personal data | Yes, a little: the installer's workspace login in `campaign_map.approved_by`, `plan_ledger.accepted_by` and `cancelled_by`, and `install_state.created_by`, and a free-text `decided_by`, in the installer's own schema. Nothing leaves the workspace. Input data is synthetic or the public Criteo dataset. | `src/loop/10_loop.sql`, `src/mapping/10_map.sql`, `src/nd_runner.py` |
| Repo visibility | PRIVATE (`proofofreach/next-dollar`) | `detect.sh` 2026-12-10 |

## Triggered tiers

T1-llm, T1-email, T1-data. Not triggered: `first-public` (no URL a stranger can reach; the repo is private), `repo-public` (still private, no outside collaborator), payments.

## Items

| ID | Status | Evidence / reason | Date |
|---|---|---|---|
| L1 spend caps | pass | Calls are bounded per run, not per user: lexical candidates ≤ 5 per CRM ID and a hard stop above 20,000 pairs for `ai_similarity` (`src/mapping/21_propose_ai.sql`), above 5,000,000 lexical pairs (`20_propose_lexical.sql`); one `ai_query` per setup run, a second only when the first returns cut-off JSON, `max_tokens` 1500 (`src/setup/10_draft_views.sql`, `src/run_sql.py`); `max_tokens` 400 per Genie parent (`src/genie_regression.py`). Jobs run only on demand; nothing is scheduled. Calls per demo run: 100 `ai_similarity` (candidate pairs), 80 `ai_classify` (campaigns), 1 `ai_query` (setup), 3 probes; Genie generate (by hand): 19 `ai_query` on demo, 14 on criteo. Criteo setup run: 675 `ai_classify`. | 2026-12-10 |
| L2 billing alert | blocked | Needs the owner: a budget alert in the Databricks account console. Free Edition also has a daily quota (P6). Measured cost, from `system.billing.usage` on 2026-12-10: on 2026-12-09, a day of development runs (several setup and verify jobs plus Genie generation), AI Functions used 8.90 DBU and model serving 0.46 DBU. That is the whole day, not one run. Who pays: the workspace owner, in addition to query compute (P17). | 2026-12-10 |
| L3 prompt injection | pass | Model output never triggers an action. Drafted SQL is never run: the runner only plans it with `EXPLAIN`/`DESCRIBE QUERY`, after rejecting anything that is not a single `SELECT`/`WITH` or that names a statement keyword (`src/run_sql.py`, `validate_drafts`, `UNSAFE`). Proposals and tags are written to their own tables and read by nothing downstream (test AI3; `scripts/check_static.sh` check 2). Injection through campaign or column names can at most change proposal text, which a person reviews. | 2026-12-10 |
| L4 human approval | pass | No proposal is applied by code. Approval is a ticked choice in step 4 of the Start here notebook, written with `current_user()` (`nd_runner.apply_mapping`); `(all suggested)` is a person's choice and is not marked `auto:`. Evidence: `scripts/test_first_run.sh` on 2026-12-11, check 3g: 10 `campaign_map` rows, all approved by the running user, none `auto:`; a second run added none. Rows also come from a person's `insert` (docs/mapping.md), or from `22_auto_approve.sql` when the owner sets `map_auto_approve_threshold` (empty by default; rows marked `auto:`; the gate warns, check `auto_approved_mappings`). Tests MP4 and AI4 fail on any auto row while the variable is empty. `setup_drafts.applied_by` is never written by code (AO1). | 2026-12-10 |
| L5 sensitive data | pass | Data-flow table in `docs/ai-features.md`: mapping sends campaign names, UTM strings, channel and CRM type; tags send campaign names; the setup agent sends table names, column names and types (no rows, no values); Genie generation sends the repo's benchmark questions. Doc warns that campaign names can hold client or product names. No regulated data in this project. | 2026-12-10 |
| L6 outages | pass | AI guard in `src/run_sql.py` (`ai_ready`): `enable_ai`, preconditions, and a probe call; on failure it prints `AI skipped (...)`, logs `ai_run_log`, and goes on without failing the job. Runbook step 8 on 2026-12-10: `enable_ai=false` gave three skip lines; `llm_endpoint=does-not-exist` skipped only the setup agent; both jobs ended SUCCESS. `ai_query` uses `failOnError => false`. A cut-off JSON answer (the model looped to `max_tokens` once on 2026-12-10) gets one retry. | 2026-12-10 |
| L7 model IDs as config | pass | `llm_endpoint` and `embedding_endpoint` are bundle variables (`databricks.yml`); defaults `databricks-meta-llama-3-3-70b-instruct`, `databricks-gte-large-en`. `ai_similarity` and `ai_classify` use Databricks-managed models that Databricks chooses and can change; `ai_similarity` is Public Preview (P11). Deprecation plan: change the variable; the verify job re-runs MA1–MA5 and AO1–AO5 on each run, with the date. Model license: see the notes on each function's docs page (P11–P14). | 2026-12-10 |
| L8 evals | pass | Value-loop Genie questions added 2026-12-11: two examples, two held-out questions, the trap "Did last month's move prove these campaigns are incremental?" (T4), and the lint `readout_without_status` (an answer that reads `plan_readout` must select `status`). GENIE_EVIDENCE `src/tests/test_mapping_ai.sql` (MA1–MA5: precision and recall against planted links), `src/tests/test_ai_outputs.sql` (AO1–AO5), the Genie eval in `next_dollar_verify` (`src/genie_regression.py`, held-out, trap and regression layers, lints). MA1 is below target and report-only; AI mapping is labeled experimental (docs/mapping.md). | 2026-12-10 |
| L9 logs | pass | `ai_run_log` (stage, status, reason, model, rows); every output table keeps the model name and a timestamp; `setup_agent_raw` keeps the last raw response; `setup_drafts` is append-only. Retention: tables in the user's own schema; no prompt holds personal data. | 2026-12-10 |
| L10 rendering | n/a | No app renders model output. The Start here notebook shows campaign names and scores as plain table cells (`display`, widget choice text); it shows no LLM text unless a person displays the setup drafts, and it never runs them. Revisit if the reserved `premium_app` is built. | 2026-12-11 |
| AI isolation | pass | The build snapshots are now taken by the verify job (stage `verify_ai`, `src/tests/00_snapshot.sql`) before the AI stage, not by the install. AI_ISO_EVIDENCE Earlier: `scripts/test_ai_isolation.sh demo` and `criteo` on 2026-12-10, 5 of 5 objects equal row by row on their keys (numbers within 1e-9 relative, other values exact). AI1–AI4 pass on demo, criteo and custom. `scripts/check_static.sh` exits 0. | 2026-12-10 |
| E1 SPF/DKIM/DMARC | n/a | The project sends no email itself. Databricks sends alert notifications from its own domain; the project owns no sending domain. | 2026-12-11 |
| E2 bounces | n/a | Handled by Databricks' notification service; the only recipient is the installing user. | 2026-12-11 |
| E3 unsubscribe | pass | Monitoring is off by default (`alert_pause_status`, `build_pause_status` default `PAUSED`, `databricks.yml`). `scripts/monitor.sh off <target>` stops every alert and the daily build. MONITOR_EVIDENCE | 2026-12-11 |
| E4 idempotent sends | pass | Each alert evaluates once per schedule (daily 07:00 UTC, quartz cron in `databricks.yml`); a retried build does not send mail, and only a state change of the alert notifies. | 2026-12-11 |
| E5 templates | n/a | Databricks' alert email template; the project has no template. | 2026-12-11 |
| D1 data inventory | pass | Logins: `campaign_map.approved_by`, `plan_ledger.accepted_by`, `plan_ledger.cancelled_by`, `install_state.created_by`; free text: `plan_ledger.decided_by`, `plan_ledger.note`, `campaign_map.note`. All in the installer's own schema. No vendor outside the workspace; alert email goes to the installer only. Listed in `docs/value-loop.md` ("Personal data"). | 2026-12-11 |
| D2 deletion | pass | Runbook in `docs/value-loop.md` ("Personal data"): the schema owner updates the login columns (for example `update plan_ledger set accepted_by = '(removed)' where accepted_by = '<login>'`). Manual by design: no file may rewrite the ledger except the cancel statement. Delta history keeps old versions until `VACUUM` (workspace retention). | 2026-12-11 |
| D3 export | pass | Plain SQL: `select * from plan_ledger where accepted_by = '<login>'` (and the other tables of D1). | 2026-12-11 |
| D4 retention | n/a | Retention is the workspace owner's: the tables live in their schema; this project deletes nothing. Revisit if the project ever stores data outside the installer's workspace. | 2026-12-11 |
| D5 soft delete | pass | A plan is cancelled, not deleted (`src/loop/16_cancel.sql`: status, cancelled_by, cancelled_at); a map row is corrected by a newer row (newest `approved_at` wins). | 2026-12-11 |
| D6 uploads | n/a | No uploads. | 2026-12-11 |
| D7 timestamps | pass | `current_timestamp()` in Databricks is UTC; schedules are UTC (`timezone_id: UTC` in `databricks.yml`). | 2026-12-11 |
| D8 encryption | pass | Unity Catalog managed tables; encryption at rest and in transit is the Databricks platform's (provider setting, not this repo). | 2026-12-11 |
| D9 CSV imports | n/a | No CSV import; inputs are tables or views. | 2026-12-11 |
| Value-loop claims | pass | Claim limits recorded in `docs/value-loop.md` ("What the loop can and cannot claim"); every surface carries `claim_scope`. Simulation 2026-12-11 (200 seeds, 4 cycles): S1 pass (4.8% of flat tests leave out 0), S2 pass (95.1% to 96.1% coverage), S3 fail (loop at or above hold in 0% of seeds in the saturated world), S4 fail (74% to 76% of the shipped gain), S5 fail (no read at one-tenth volume). So C6 (feedback into the planner) was not built, and the docs say the loop measures and does not improve the plan. Test SC1 (`src/tests/test_loop_sim.sql`) checks the quoted numbers. | 2026-12-11 |
| Repo exposure (R) | n/a | Repo is PRIVATE; no outside collaborator. Revisit before it goes public. `scan-repo.sh`: no secrets in tracked files, no tracked env files, no CI. | 2026-12-10 |

L6 evidence: `next_dollar_setup -t demo` with `enable_ai=false` and with `llm_endpoint=does-not-exist` (2026-12-10); results in the README Tests section. `scan-repo.sh` (2026-12-10): no secrets in tracked files, no tracked env files, no CI.

## Accepted risks

| ID | Accepted by | Reason | Revisit when |
|---|---|---|---|
| L2 | not yet accepted: owner decision pending | Free Edition workspace, on-demand jobs only, bounded calls per run (L1). | Before any paid workspace runs the setup or verify job on a schedule. |
