# Input contract

The accelerator reads three tables (or views) in your target schema, and three optional ones. Map your own sources to them and run `scripts/install.sh custom` (the `custom` target loads no sample data). Step 2 of the Company setup notebook (`02_company_setup`) writes these views for you: name your source tables, check the statements and the totals it shows, and set `create_views` to `yes`. It matches columns by name and type, divides a `_micros` cost column by 1,000,000, and prints `<fill in>` for a column it cannot match.

| Table | Columns | Grain | Notes |
|---|---|---|---|
| `input_spend` | `campaign_id STRING, channel STRING, date DATE, spend DOUBLE` | campaign × day | Media cost in one currency. `channel` is free text (Search, Social, …). |
| `input_platform_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What the ad platform reports. `value` is optional (NULL is fine). |
| `input_booked_conversions` | `campaign_id STRING, date DATE, conversions DOUBLE, value DOUBLE` | campaign × day | What your own records credit to the campaign: orders, CRM opportunities, finance-approved leads. Use the attribution rule your finance team trusts. `value`: money value of the booked conversions, in the same currency as spend. For B2B this is pipeline value. Required when `primary_outcome = value`. |

Rules:

- **One currency.** All spend and all booked value must be in one currency. The accelerator does no currency conversion. Set the bundle variable `currency` to its ISO 4217 code (default `USD`), or to `none` when cost has no currency unit. It sets the money format in the brief, the dashboard and the Genie agent; the math does not depend on it.
- `campaign_id` must match between `input_spend` and `input_platform_conversions`. In `input_booked_conversions`, use the campaign ID your CRM carries. The campaign map links it to the ad-platform ID. An ID that already equals a spend ID needs no map row. See [mapping.md](mapping.md).
- Missing days count as zero.
- Date platform conversions by the day they happened. Date booked conversions by the cohort date: the day of the lead or click that produced them. This keeps spend and outcomes on the same day.
- Booked outcomes arrive late. Set `maturity_days` to your typical lead-to-opportunity lag. The model leaves out the newest `maturity_days` days. If you do not, new campaigns look worse than they are. The `custom` target uses `maturity_days = auto`: a coarse scan of eight cutoffs, not a measured lag curve ([readiness.md](readiness.md)).
- `primary_outcome = auto` (the `custom` default) plans on booked value when your booked table has value, else on booked conversions.
- "Booked" is your attribution, not proven incrementality. Use holdout tests to confirm before moving large budgets.

## Optional tables

The build creates these empty if they do not exist. A table or view you create with the same name is kept. The two campaign lists are optional for the build, but mapping proposals need them: without names, proposals compare IDs only and usually find nothing.

| Table | Columns | Used by |
|---|---|---|
| `input_source_campaigns` | `campaign_id STRING, campaign_name STRING, channel STRING, status STRING, utm_campaign STRING` | Mapping proposals, channel tags, the unmatched queue. The ad-platform campaign list. |
| `input_crm_campaigns` | `crm_campaign_id STRING, crm_campaign_name STRING, campaign_type STRING, utm_campaign STRING` | Mapping proposals, the unmatched queue. The CRM campaign list. |
| `readiness_reference` | `metric STRING, period_start DATE, period_end DATE, value DOUBLE, source STRING` | The readiness check `crm_tieout`. Numbers from a CRM report you trust; `metric` is `booked_conversions` or `booked_value`. |

```sql
insert into my_catalog.next_dollar_custom.readiness_reference values
  ('booked_value', date'2026-07-01', date'2026-07-31', 41250000, 'Salesforce report: Pipeline by lead month');
```

The build checks every input before it builds the model. See [readiness.md](readiness.md).

## Example

Example mapping for Google Ads (Lakeflow Connect) and Salesforce:

```sql
create or replace view my_catalog.next_dollar.input_spend as
select cast(campaign_id as string) as campaign_id, 'Search' as channel, segments_date as date, metrics_cost_micros / 1e6 as spend
from my_catalog.google_ads.campaign_stats;

create or replace view my_catalog.next_dollar.input_platform_conversions as
select cast(campaign_id as string) as campaign_id, segments_date as date, metrics_conversions as conversions, metrics_conversions_value as value
from my_catalog.google_ads.campaign_stats;

-- Date each opportunity by the created date of the lead that produced it, not by the opportunity's own date.
-- campaign_id here is the CRM's campaign ID. The campaign map links it to the ad-platform ID; see docs/mapping.md.
create or replace view my_catalog.next_dollar.input_booked_conversions as
select l.utm_campaign_id as campaign_id, to_date(l.created_date) as date, count(*) as conversions, sum(o.amount) as value
from my_catalog.salesforce.opportunity o
join my_catalog.salesforce.lead l on l.converted_opportunity_id = o.id
where o.stage_name not in ('Closed Lost')
group by all;
```

The connector table and column names above are illustrative. Check them against your own connector output.
