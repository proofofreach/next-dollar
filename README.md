# Next Dollar · Where should your ad budget go?

Next Dollar helps media buyers **decide whether to move ad spend**. Compare platform results with sales outcomes in Databricks, try a different allocation at the same budget and see what would make it fail. The **SQL evidence** tab is one click away.

**Would you buy a $20 lead or a $100 lead?** At this fictional 50-person startup, the cheapest leads cost three times as much per sales opportunity as search. The team spends $60,000 a month across four campaigns. The figures cover 90 days of leads after allowing for the sales lag.

| Channel | Monthly spend | Cost per lead | Opportunities in 90 days | Cost per opportunity |
|---|---:|---:|---:|---:|
| Non-brand search | $30,000 | $100 | 90 | $1,000 |
| LinkedIn | $18,000 | $60 | 36 | $1,500 |
| Meta | $9,000 | **$20** | 9 | **$3,000** |
| Review sites | $3,000 | $100 | 18 | $500 |

**Hold the budget and investigate Meta first.** Trace ten leads through the CRM. Did the campaign attract poor fits, lose tracking IDs or miss sales follow-up? Each cause calls for a different fix. Review sites look promising, but only 18 opportunities support that estimate.

**Before moving $1,000 from LinkedIn to search, check win rates.** If sales closes 30% of LinkedIn opportunities and 15% of search opportunities, media spend per customer works out to **$5,000 on LinkedIn vs. $6,667 on search**. That reverses the ranking.

[See the pilot, stop rules and two SQL queries](docs/startup-guide.md) · [Download the interactive offline demo](docs/budget-review.html) and open it locally.

## Try it in Databricks

```bash
git clone https://github.com/proofofreach/next-dollar.git && cd next-dollar
databricks auth login
scripts/install.sh demo
```

Use a workspace with Unity Catalog and serverless compute, [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) v1.30+, `jq` and Python 3. [Free Edition is for non-commercial use](https://docs.databricks.com/aws/en/getting-started/free-edition-limitations). A [notebook-only install](docs/no-cli.md) is also available with fewer features.

Open the **Budget review dashboard** link printed by the installer. The demo uses a separate synthetic B2B dataset. Here's what to look for.

1. **Check the channel rankings.** Content Syndication has the cheapest lead at $58.52, yet each sales-accepted opportunity costs $2,955. Paid Search costs $1,338 per opportunity. [Run the channel SQL](docs/startup-guide.md#sql-for-the-weekly-review).
2. **Compare three choices.** Hold spend, cap each campaign change at ±10%, or allow up to ±50%. Total eligible spend stays fixed within rounding. Check the excluded campaigns before applying any figures to your budget.
3. **Find the break-even point.** Open the interactive stress test and select **Run all**. On the full plan, move the slider from 41% to 40%. The gains from increasing spend stop covering the losses from cuts. The slider represents the share of projected gains you realize, with losses held fixed.

![Databricks notebook comparing a fixed-budget plan with holding spend on synthetic data](docs/screenshots/budget-review.png)

## Run a 20-minute weekly review

| Time | Owner | What to do |
|---|---|---|
| 5 min | Analyst | Check the refresh date, unmatched CRM records and excluded spend. Reconcile totals with ad statements and the CRM. |
| 5 min | Buyer and sales | Open **Attribution & growth**. Pick one disagreement between platform and CRM results. Check win rates and deal sizes. |
| 5 min | Buyer | Open **Budget review**. Compare the plans and check whether the proposed winners can absorb more spend. |
| 5 min | Growth lead | Hold, fix a data issue or approve a bounded test. Record the amount, owner, success metric, stop rule and review date. |

Next Dollar never changes an ad account. The buyer applies approved changes manually. CRM attribution alone cannot establish whether ads caused additional sales. After the conversion lag, review spend per new customer and gross profit with finance. Track reporting hours saved separately. Moving money between channels does not reduce total spend.

## How much evidence do you have?

- **Campaign coverage.** The planner requires positive spend and at least 30 attributed conversions per campaign. In the startup example, search and LinkedIn cover 80% of spend. Two campaigns are too few for the built-in test.
- **Public data.** In the [Criteo case study](docs/findings.md), 158 of 487 eligible campaigns changed cost-per-conversion quartile when we switched from post-click counts to advertiser credit. The campaigns represent separate advertisers.
- **A plan that loses.** In a [synthetic stress test](docs/truth-scoring.md), the same fixed-budget plan increases pipeline by 8.1% when the model's assumptions hold and reduces it by 1.9% when the top performers are saturated. The planner assumes one response curve across campaigns. It cannot detect saturation.
- **Follow-up.** Only the default fixed-budget ±50% plan can be accepted in **Start here**. Check the staged daily spend before proceeding. **Did the move work?** compares attributed conversion counts after 28 days plus the conversion lag. It needs at least eight qualifying campaigns and can still be inconclusive. [See test requirements](docs/value-loop.md).

## Your own data in 3 steps

1. Load [three daily inputs](docs/input-contract.md) into Databricks for each campaign. Supply spend, platform conversions and outcomes from your CRM or order system. Date CRM outcomes by the lead or click that produced them. Use one currency and allow for conversion lag.
2. Run `scripts/install.sh custom --schema growth_budget`. If the schema is empty, the installer exits with code 2. Open **Start here**, connect the tables, review [readiness](docs/readiness.md) and approve correct [campaign links](docs/mapping.md). Rerun the command.
3. Open **Budget review**. Confirm which outcome the planner uses. By default it uses mapped monetary value when available, otherwise conversion counts. Review warnings and compare the totals with a trusted report before changing spend.

The AI/BI dashboard, [review notebook](01_budget_review.py) and Genie use the same [SQL planner](src/core/40_functions.sql). Analysts can inspect `plan_budget`, `budget_summary` and `budget_brief` directly. [See how the model works](docs/how-it-works.md).

<details>
<summary><strong>Setup, troubleshooting and cleanup</strong></summary>

| Issue | What to check |
|---|---|
| Wrong workspace | Run `databricks auth login` and select the intended profile with `DATABRICKS_CONFIG_PROFILE`. |
| Wrong catalog or warehouse | Pass `--catalog`, `--schema` or `--warehouse` to the installer. See [configuration](docs/configuration.md) for saved defaults. |
| Build stopped | Open `readiness_report`. Fix each failed hard check and rerun the installer. |
| CRM totals disagree | Check campaign links, deduplication and cohort dates. Supply `readiness_reference` to enable the CRM comparison. |
| Campaign missing from a plan | Check spend and conversion counts in `campaign_economics` after excluding recent days. |

[Monitoring](docs/monitoring.md) is opt-in. Run `scripts/monitor.sh on demo` to enable a daily demo build and alerts for mapping, attribution drift and spend pacing. See [AI features](docs/ai-features.md) and [verification instructions](docs/tests.md#budget-review).

To remove the demo deployment, run `databricks bundle destroy -t demo`. The `custom` and `criteo` schemas are managed separately. Their data, campaign links and plan history persist after bundle removal.

</details>

## License

Code: [Apache-2.0](LICENSE). The synthetic sample is generated by this repo (Apache-2.0). The Criteo Attribution Modeling for Bidding dataset (case study only; not included) is CC BY-NC-SA 4.0 (Criteo AI Lab; Diemert, Meynet, Galland and Lefortier, AdKDD 2017, [arXiv:1707.06409](https://arxiv.org/abs/1707.06409)); tables and findings derived from it are shared under the same license.

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators.

## Disclaimer

This is an independent project, provided **as-is** for illustrative and educational purposes. It is not an official Databricks product, is not affiliated with or endorsed by Databricks or Criteo, and is not covered by any support or warranty. Review, test and adapt it before using it for budget decisions. The cost of running it in your workspace is your responsibility.
