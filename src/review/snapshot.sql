-- Read-only. Run in the installed schema. Each plan spends the same eligible budget.
-- Use the exact rounded campaign allocations and outcome columns from the shipped planner.
with plans as (
  select * from plan_budget_many(transform(array(0, 1, 2), i -> named_struct(
    'plan_id', i, 'extra_budget', 0d, 'elasticity', 0.5d,
    'max_scale', if(i = 1, 1.1d, 1.5d), 'min_scale', if(i = 1, 0.9d, 0.5d),
    'optimize_on', if(i = 2, 'platform', 'primary'), 'extra_pct', cast(null as double))))
),
allocations as (
  select campaign_id, array_sort(collect_list(named_struct(
    'id', plan_id, 'after', spend_after, 'cap', cap_status,
    'change', if(primary_outcome = 'value', value_after - value_before, booked_after - booked_before)
  ))) as plans
  from plans cross join run_settings group by campaign_id
),
recent as (
  select campaign_id, max(date) filter (where spend > 0) as last_spend
  from campaign_daily group by campaign_id
),
campaigns as (
  select e.campaign_id as id, e.channel, round(e.spend, 2) as spend,
         e.platform_conversions as platform, e.booked_conversions as booked,
         e.booked_value as value, e.reliable as eligible, a.plans,
         r.last_spend, coalesce(datediff(max(r.last_spend) over (), r.last_spend) >= 14, true) as paused
  from campaign_economics e
  left join allocations a using (campaign_id)
  left join recent r using (campaign_id)
)
select to_json(named_struct(
  'settings', (select struct(primary_outcome, currency, as_of_date, mature_through, period_days,
                              maturity_days, platform_label, booked_label, value_label) from run_settings),
  'checks', (select array_sort(collect_list(struct(
                check_id, status as gate_status,
                case when status = 'pass' and value is null and check_id in ('crm_tieout', 'immature_cohorts')
                     then 'not checked' else status end as status,
                detail, next_step, as_of_date, mature_through)))
             from readiness_report),
  'rows', (select array_sort(collect_list(struct(*))) from campaigns)
)) as snapshot
