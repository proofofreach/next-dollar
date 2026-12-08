# Input contract

The accelerator reads three tables (or views) in your target schema. Map your own sources to them, set `dataset: custom`, and run the build job.

| Table | Columns | Grain | Notes |
|---|---|---|---|
| `input_spend` | `campaign_id STRING, channel STRING, date DATE, spend DOUBLE` | campaign × day | Media cost in one currency. `channel` is free text (Search, Social, …). |
| `input_platform_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What the ad platform reports. `value` is optional (NULL is fine). |
| `input_booked_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What your own records credit to the campaign: orders, CRM opportunities, finance-approved leads. Use the attribution rule your finance team trusts. |

Rules:

- `campaign_id` must match across the three tables. Missing days count as zero.
- Date conversions by the day they happened, not the day they were reported.
- For B2B, booked conversions lag clicks by weeks. Leave out cohorts younger than your typical lead-to-opportunity lag, or the newest campaigns will look worse than they are.
- "Booked" is your attribution, not proven incrementality. Use holdout tests to confirm before moving large budgets.

Example mapping for Google Ads (Lakeflow Connect) and Salesforce:

```sql
create or replace view my_catalog.next_dollar.input_spend as
select cast(campaign_id as string) as campaign_id, 'Search' as channel, segments_date as date, metrics_cost_micros / 1e6 as spend
from my_catalog.google_ads.campaign_stats;

create or replace view my_catalog.next_dollar.input_platform_conversions as
select cast(campaign_id as string) as campaign_id, segments_date as date, metrics_conversions as conversions, metrics_conversions_value as value
from my_catalog.google_ads.campaign_stats;

create or replace view my_catalog.next_dollar.input_booked_conversions as
select utm_campaign_id as campaign_id, to_date(created_date) as date, count(*) as conversions, sum(amount) as value
from my_catalog.salesforce.opportunity
where stage_name not in ('Closed Lost')
group by all;
```

The connector table and column names above are illustrative. Check them against your own connector output.
