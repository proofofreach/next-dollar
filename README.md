# Next Dollar · Where should your ad budget go?

Next Dollar helps media buyers **decide whether to move ad spend**. Compare platform results with sales outcomes in Databricks, try a different allocation at the same budget and see what would make it fail. The **SQL evidence** tab is one click away.

## Start here

1. In Databricks, select **Workspace → Create → Git folder**. Enter `https://github.com/proofofreach/next-dollar.git`.
2. Open [00_START_HERE](00_START_HERE.py) and select **Run all**. Try the interactive sample while the dashboard builds. No terminal or company data needed.
3. Select **Open Budget review**. Bookmark that dashboard for your weekly review.

**Try one decision.** Content Syndication leads cost $58.52 in the synthetic example. Yet each sales-accepted opportunity costs $2,955.19, over twice the $1,337.69 for Paid Search. Open **Channels** to see why. In the notebook, move the ±50% plan slider from 41% to 40%. Watch when holding spend wins.

The sample uses notebook compute, a SQL warehouse and a separate Unity Catalog schema. [Check permissions and setup](docs/no-cli.md) or [download the offline example](docs/budget-review.html) and open it locally. [Free Edition is for non-commercial use](https://docs.databricks.com/aws/en/getting-started/free-edition-limitations).

**Already installed?** Go straight to your published dashboard. **Bringing company data?** Open [02_company_setup](02_company_setup.py) and use a separate schema.

<details>
<summary><strong>Full install with the Databricks CLI, Genie, jobs and verification</strong></summary>

```bash
git clone https://github.com/proofofreach/next-dollar.git && cd next-dollar
databricks auth login
scripts/install.sh demo
```

Use Unity Catalog, serverless compute, [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) v1.30+, `jq` and Python 3. Open the **Budget review dashboard** link printed by the installer. For the slider, open the interactive stress test link and select **Run all**. The CLI creates a separate deployment. You can skip the sample notebook.

</details>

## One dashboard, six questions

| Page | What to look for |
|---|---|
| **Budget review** | Hold spend or test a change? Compare the same budget under three plans and check the downside. |
| **Channels** | Where do cheap leads turn into expensive sales opportunities? |
| **Campaign moves** | Which campaigns would gain or lose spend? Which were excluded? |
| **Test results** | Has enough data arrived to judge a recorded plan? |
| **Data checks** | Are the dates, campaign links and totals trustworthy? |
| **SQL evidence** | Which query produced the figures? |

![Databricks notebook comparing a fixed-budget plan with holding spend on synthetic data](docs/screenshots/budget-review.png)

## How a 50-person team can use it

A fictional startup spends $60,000 per month. Meta leads cost $20 versus $100 for search. After the sales lag, Meta costs **$3,000 per opportunity** versus **$1,000 for search**. Before cutting spend, the buyer traces ten leads with sales to check for poor fit, missing tracking IDs or slow follow-up.

[See the four-channel breakdown, pilot, stop rules and two SQL queries](docs/startup-guide.md).

## Run a 20-minute weekly review

| Time | Owner | What to do |
|---|---|---|
| 5 min | Analyst | Check the refresh date, unmatched CRM records and excluded spend. Reconcile totals with ad statements and the CRM. |
| 5 min | Buyer and sales | Open **Channels**. Pick one disagreement between platform and CRM results. Check win rates and deal sizes. |
| 5 min | Buyer | Open **Budget review**. Compare the plans and check whether the proposed winners can absorb more spend. |
| 5 min | Growth lead | Hold, fix a data issue or approve a bounded test. Record the amount, owner, success metric, stop rule and review date. |

Next Dollar never changes an ad account. The buyer applies approved changes manually. CRM attribution alone cannot establish whether ads caused additional sales. After the conversion lag, review spend per new customer and gross profit with finance. Track reporting hours saved separately. Moving money between channels does not reduce total spend.

## How much evidence do you have?

- **Campaign coverage.** The planner requires positive spend and at least 30 attributed conversions per campaign. In the startup example, search and LinkedIn cover 80% of spend. Two campaigns are too few for the built-in test.
- **Public data.** In the [Criteo case study](docs/findings.md), 158 of 487 eligible campaigns changed cost-per-conversion quartile when we switched from post-click counts to advertiser credit. The campaigns represent separate advertisers.
- **A plan that loses.** In a [synthetic stress test](docs/truth-scoring.md), the same fixed-budget plan increases pipeline by 8.1% when the model's assumptions hold and reduces it by 1.9% when the top performers are saturated. The planner assumes one response curve across campaigns. It cannot detect saturation.
- **Follow-up.** Only the default fixed-budget ±50% plan can be accepted in **Company setup**. Check the staged daily spend before proceeding. **Test results** compares attributed conversion counts after 28 days plus the conversion lag. It needs at least eight qualifying campaigns and can still be inconclusive. [See test requirements](docs/value-loop.md).

## Your own data in 3 steps

1. Load [three daily inputs](docs/input-contract.md) into Databricks for each campaign. Supply spend, platform conversions and outcomes from your CRM or order system. Date CRM outcomes by the lead or click that produced them. Use one currency and allow for conversion lag.
2. Run `scripts/install.sh custom --schema growth_budget`. If the schema is empty, the installer exits with code 2. Open **Company setup**, connect the tables, review [readiness](docs/readiness.md) and approve correct [campaign links](docs/mapping.md). Rerun the command.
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

For notebook sample cleanup, see [the setup guide](docs/no-cli.md#remove-the-sample). To remove the CLI demo deployment, run `databricks bundle destroy -t demo`. The `custom` and `criteo` schemas are managed separately. Their data, campaign links and plan history persist after bundle removal.

</details>

## License

Code: [Apache-2.0](LICENSE). The synthetic sample is generated by this repo (Apache-2.0). The Criteo Attribution Modeling for Bidding dataset (case study only; not included) is CC BY-NC-SA 4.0 (Criteo AI Lab; Diemert, Meynet, Galland and Lefortier, AdKDD 2017, [arXiv:1707.06409](https://arxiv.org/abs/1707.06409)); tables and findings derived from it are shared under the same license.

This project extends ideas in Databricks' [Multi-touch Attribution](https://github.com/databricks-industry-solutions/multi-touch-attribution) and [Media Mix Modeling](https://github.com/databricks-industry-solutions/media-mix-modeling) accelerators.

## Disclaimer

This is an independent project, provided **as-is** for illustrative and educational purposes. It is not an official Databricks product, is not affiliated with or endorsed by Databricks or Criteo, and is not covered by any support or warranty. Review, test and adapt it before using it for budget decisions. The cost of running it in your workspace is your responsibility.
