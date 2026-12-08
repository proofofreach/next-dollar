-- Reconciliation metric view: platform-reported vs booked conversions as governed measures,
-- so the dashboard, Genie and SQL users all get the same definitions at any grain.

create or replace view {{catalog}}.{{schema}}.reconciliation_metrics
with metrics
language yaml
as $$
  version: 1.1
  source: {{catalog}}.{{schema}}.campaign_daily
  comment: "Platform-reported vs booked conversions. Platform = what the ad platform claims; Booked = what the advertiser's books credit. Booked is the advertiser's attribution, not proven incrementality."
  dimensions:
    - name: Campaign
      expr: campaign_id
      synonyms: [campaign, campaign id]
    - name: Channel
      expr: channel
    - name: Date
      expr: date
    - name: Week
      expr: "DATE_TRUNC('WEEK', date)"
    - name: Month
      expr: "DATE_TRUNC('MONTH', date)"
  measures:
    - name: Spend
      expr: SUM(spend)
      synonyms: [cost, budget]
    - name: Platform Conversions
      expr: SUM(platform_conversions)
      synonyms: [vendor conversions, reported conversions, platform-reported conversions]
    - name: Booked Conversions
      expr: SUM(booked_conversions)
      synonyms: [conversions, booked, CRM conversions, credited conversions]
    - name: Booked Share
      expr: "MEASURE(`Booked Conversions`) / MEASURE(`Platform Conversions`)"
      comment: "Share of platform-reported conversions that appear in the books."
      synonyms: [credit share, match rate, reconciliation rate]
    - name: Overclaimed Conversions
      expr: "MEASURE(`Platform Conversions`) - MEASURE(`Booked Conversions`)"
      comment: "Platform-reported conversions with no booked match. Negative means the books show more than the platform."
    - name: CPA Platform
      expr: "MEASURE(`Spend`) / MEASURE(`Platform Conversions`)"
      synonyms: [vendor CPA, platform CPA, reported CPA]
    - name: CPA Booked
      expr: "MEASURE(`Spend`) / MEASURE(`Booked Conversions`)"
      synonyms: [CPA, cost per conversion, booked CPA]
    - name: Spend Without Booked Credit
      expr: "MEASURE(`Spend`) * (1 - LEAST(MEASURE(`Booked Conversions`) / MEASURE(`Platform Conversions`), 1))"
      comment: "Spend in proportion to the platform-reported conversions the books do not confirm. A sizing number for the reconciliation gap, not money wasted."
$$;
