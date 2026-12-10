# Campaign map

Ad platforms and CRMs rarely use the same campaign IDs. Next Dollar joins booked outcomes to spend only through an approved map. What cannot be joined goes to a review queue, and the readiness gate refuses to plan when too little of your booked outcome maps to spend ([readiness.md](readiness.md)).

## Life cycle

1. **Inputs.** `input_booked_conversions.campaign_id` holds the ID your CRM carries. `input_spend` holds the ad-platform ID. Two optional tables help the proposals: `input_source_campaigns` (the ad-platform campaign list) and `input_crm_campaigns` (the CRM campaign list). See [input-contract.md](input-contract.md).
2. **Resolve (every build, no AI).** The `mapping` task (`src/mapping/10_map.sql`) builds `campaign_map_effective`. For each CRM campaign ID: an approved `campaign_map` row wins; else an ID that also exists in `input_spend` maps to itself (`exact`); else it is `unmatched`. A map row that points to a spend ID that does not exist is `map_target_missing`. A map row with a NULL source ID is `not_paid`.
3. **Join.** `input_booked_mapped` is the booked table with the resolved spend ID. `gold` reads booked outcomes only from it. Unmapped rows are left out of every total.
4. **Queue.** `unmatched_campaigns` lists CRM campaigns with booked outcome and no mapped ad campaign (`booked_no_spend`), and spend campaigns with no mapped booked outcome (`spend_no_booked`), largest first.
5. **Propose (setup or verify job, on demand).** `next_dollar_setup` scores candidate pairs and writes `campaign_map_proposals`. Proposals change no number.
6. **Approve (a person, in SQL).** Copy the rows you checked into `campaign_map`. Then run the build again. The gate re-checks the match rate.

Before this iteration, a booked campaign with no spend rows appeared in `campaign_daily` with zero spend. Now it goes to the queue and is left out of every total.

`campaign_map` is never replaced, dropped or truncated by this project. The `custom` schema is not bundle-managed, so `bundle destroy -t custom` keeps your map. Destroying the `demo` target drops its schema, with its seeded map.

## Approve proposals

```sql
-- Review
select crm_campaign_id, crm_text, source_campaign_id, source_text, confidence, margin
from campaign_map_proposals where suggested order by confidence desc;

-- Approve the ones you checked
insert into campaign_map
select crm_campaign_id, source_campaign_id, method, confidence, current_user(), current_timestamp(), 'approved from proposal'
from campaign_map_proposals
where rank = 1 and crm_campaign_id in ('<id>', '<id>');

-- Mark a CRM campaign that has no ad campaign
insert into campaign_map values ('<crm id>', null, 'not_paid', null, current_user(), current_timestamp(), 'event, not paid media');
```

Then run `scripts/install.sh <target>` again.

To correct a link, insert a newer row for the same CRM ID. The newest `approved_at` wins.

## How proposals are scored

In scope: CRM IDs that resolve as `unmatched`, `map_target_missing` or `seed`. IDs approved by a person are out of scope.

1. **Candidates (no AI).** `src/mapping/20_propose_lexical.sql` compares each in-scope CRM campaign with every ad-platform campaign. The texts are `name | UTM campaign | CRM type` and `name | UTM campaign | channel`. It computes `utm_equal` (both UTMs present and equal after normalizing), a token Jaccard score and a Levenshtein similarity. `lexical_score` is 1.0 when the UTMs are equal, else `0.6 × Jaccard + 0.4 × Levenshtein`. It keeps the 5 best pairs per CRM ID plus every UTM match. It refuses more than 5,000,000 pairs.
2. **AI score (`ai:` stage).** `src/mapping/21_propose_ai.sql` calls `ai_similarity` once per candidate pair. `confidence` is the mean of `ai_similarity` and `lexical_score`, or 1.0 when the UTMs are equal.
3. **Suggestion.** `rank` 1 is the best pair per CRM ID. `margin` is its lead over rank 2. `suggested` is rank 1 with `confidence` at or above `map_review_threshold` (default 0.60).

Why the mean: the `ai_similarity` score "is relative and should only be used for ranking" (P11, [ai_similarity](https://docs.databricks.com/aws/en/sql/language-manual/functions/ai_similarity)). It is not a probability. The lexical score is an independent, deterministic signal. A pair that both rank high is safer than one that only the model likes. `confidence` is therefore a ranking aid, not a probability that the link is right.

With AI off (`enable_ai=false`, or the endpoint is unavailable), the proposals are the lexical ones, with `ai_score` NULL.

The thresholds were calibrated on synthetic campaign names. Check every proposal on your own names.

## Measured on the demo (2026-12-09) — experimental

The demo plants 16 mismatched campaigns in four naming styles (4 each) and 4 CRM campaigns with no ad campaign. The seeded map holds the 16 true links, so the tests can compare. Precision = correct suggestions ÷ suggestions (a suggestion for a CRM-only campaign is wrong). Recall = mismatched campaigns with a correct suggestion ÷ 16.

| Test | Rule | Precision | Recall |
|---|---|---|---|
| MA1 | AI proposals, `confidence >= 0.60` (target: precision ≥ 0.90, recall ≥ 0.80) | 1.00 (7 of 7) | 0.44 (7 of 16) |
| MA2 | Lexical baseline, `lexical_score >= 0.60` | 1.00 (4 of 4) | 0.25 (4 of 16) |
| MA3 | Strict cut: `confidence >= 0.90` and `margin >= 0.10` | 1.00 (4 of 4) | 0.25 (4 of 16) |
| MA4 | CRM-only campaigns with a suggestion | none | |

**AI mapping is experimental.** MA1 misses its recall target at every allowed threshold. Rank 1 was the right campaign for 12 of the 16 mismatched campaigns, so no threshold can reach 13 of 16. At 0.50 the AI proposals reach precision 0.92 (11 of 12) and recall 0.69; at 0.55, precision 1.00 and recall 0.50. The four misses: in three, the right campaign was not among the five lexical candidates (two short-form names such as `FY26 Germany - RTG (WB)`, and one name cut to `Paid Search | Enterpri(legacy)`); in one, the model ranked the right campaign second. MA1 and MA3 therefore report instead of failing the verify job. MA4 and MA5 still fail it.

The AI score beats the lexical baseline: recall 0.44 against 0.25 at the same threshold, with no wrong suggestion. Links with equal UTMs (one naming style) are found by both.

## Auto-approve (off by default)

`map_auto_approve_threshold` is empty by default, and nothing is approved without a person. If you set it to a number between 0.5 and 1, `src/mapping/22_auto_approve.sql` inserts every proposal with rank 1, confidence at or above the threshold, margin at least 0.10, a source campaign with spend, a CRM ID that is unmatched or whose target is missing, and no stronger rank-1 proposal for the same source campaign. It marks the rows `approved_by = 'auto:threshold=<x>'`, `method = 'auto_<method>'`. It never updates or deletes a row.

The trade-off: with the threshold set, a model score decides which booked outcomes count, so plan numbers can change without a person's review. The gate warns with the count (`auto_approved_mappings`). The demo, `criteo` and `messy` never set it.

## Vector Search candidates (optional, off by default)

For very large campaign lists, the lexical cross join gets slow (it refuses more than 5,000,000 pairs). The Vector Search option (AI Search, P15, [AI Search](https://docs.databricks.com/aws/en/vector-search/vector-search), [vector_search function](https://docs.databricks.com/aws/en/sql/language-manual/functions/vector_search)) adds, for each CRM campaign in scope, the 5 nearest ad-platform campaigns by embedding to the lexical candidates.

```bash
scripts/setup_vector_search.sh demo     # endpoint, map_source_texts, Delta Sync index map_source_index
databricks bundle run next_dollar_setup -t demo --params enable_vector_search=true
```

- The script reuses or creates the endpoint named by `vector_search_endpoint` (STANDARD). Free Edition allows one AI Search endpoint with one search unit and no Direct Vector Access index (P6), so the index is a Delta Sync index on `map_source_texts`, embedded with `embedding_endpoint` (`databricks-gte-large-en`), triggered sync.
- **A Delta Sync index runs its own sync pipeline.** On Free Edition that pipeline counts against "one active pipeline per pipeline type". Do not run an install while the index syncs.
- `src/mapping/21v_vector_candidates.sql` adds the new pairs with `candidate_source = 'vector_search'` and the same lexical features. `21_propose_ai.sql` then scores all candidates as before. If the index does not answer, the stage is skipped with `AI skipped (...): vector search index not found; run scripts/setup_vector_search.sh` and the lexical candidates are used.
- Sent to the embedding model: the ad-platform campaign texts (index build) and the CRM campaign texts (queries). No spend or outcome.

Verified on Free Edition on 2026-12-10, on the demo: the endpoint was ready at once; the index took 19 minutes to come online. The setup job added 52 candidate pairs (152 in all). The right ad campaign was among the candidates for 14 of the 16 mismatched campaigns, against 13 with lexical candidates alone, and ranked first for 12. MA1 did not change: precision 1.00 (7 of 7), recall 0.44 (7 of 16) at 0.60. On 80 campaigns the option adds little; it is for campaign lists too large for the cross join.

To remove it: `databricks vector-search-indexes delete-index <catalog>.<schema>.map_source_index`, `databricks vector-search-endpoints delete-endpoint next-dollar-vs`, and drop `map_source_texts`.
