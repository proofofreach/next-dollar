# Input contract

The accelerator reads three tables (or views) in your target schema. Map your own sources to them and run `scripts/install.sh custom` (the `custom` target loads no sample data).

| Table | Columns | Grain | Notes |
|---|---|---|---|
| `input_spend` | `campaign_id STRING, channel STRING, date DATE, spend DOUBLE` | campaign × day | Media cost in one currency. `channel` is free text (Search, Social, …). |
| `input_platform_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What the ad platform reports. `value` is optional (NULL is fine). |
| `input_booked_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What your own records credit to the campaign: orders, CRM opportunities, finance-approved leads. Use the attribution rule your finance team trusts. `value`: money value of the booked conversions, in one currency. For B2B this is pipeline dollars. Required when `primary_outcome = value`. |

Rules:

- `campaign_id` must match across the three tables. Missing days count as zero.
- Date platform conversions by the day they happened. Date booked conversions by the cohort date: the day of the lead or click that produced them. This keeps spend and outcomes on the same day.
- Booked outcomes arrive late. Set `maturity_days` to your typical lead-to-opportunity lag. The model leaves out the newest `maturity_days` days. If you do not, new campaigns look worse than they are.
- If `value` is NULL in your booked table, set `primary_outcome=booked`.
- "Booked" is your attribution, not proven incrementality. Use holdout tests to confirm before moving large budgets.

Example mapping for Google Ads (Lakeflow Connect) and Salesforce:

```sql
create or replace view my_catalog.next_dollar.input_spend as
select cast(campaign_id as string) as campaign_id, 'Search' as channel, segments_date as date, metrics_cost_micros / 1e6 as spend
from my_catalog.google_ads.campaign_stats;

create or replace view my_catalog.next_dollar.input_platform_conversions as
select cast(campaign_id as string) as campaign_id, segments_date as date, metrics_conversions as conversions, metrics_conversions_value as value
from my_catalog.google_ads.campaign_stats;

-- Date each opportunity by the created date of the lead that produced it, not by the opportunity's own date.
-- Joining opportunities to campaign ids is the hard part. It is not solved here: this assumes the lead carries the campaign id.
create or replace view my_catalog.next_dollar.input_booked_conversions as
select l.utm_campaign_id as campaign_id, to_date(l.created_date) as date, count(*) as conversions, sum(o.amount) as value
from my_catalog.salesforce.opportunity o
join my_catalog.salesforce.lead l on l.converted_opportunity_id = o.id
where o.stage_name not in ('Closed Lost')
group by all;
```

The connector table and column names above are illustrative. Check them against your own connector output.
