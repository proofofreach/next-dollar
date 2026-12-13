, checks as (
  select count(distinct check_id) = 12
     and count_if(status = 'fail') = 0
     and bool_and(as_of_date = (select as_of_date from run_settings)
                  and mature_through = (select date_sub(as_of_date, maturity_days) from run_settings)) as ready
  from readiness_report
),
score as (
  select plan_id, campaign_id, spend_before, spend_after,
         if(primary_outcome = 'value', value_after - value_before,
            booked_after - booked_before) as delta
         /* hidden outcome */
  from plans cross join run_settings
  /* hidden curves */
),
totals as (
  select plan_id,
         sum(greatest(spend_before - spend_after, 0)) as shifted,
         sum(greatest(delta, 0)) as gains,
         sum(greatest(-delta, 0)) as losses,
         sum(delta) as modeled,
         count(*) as n,
         abs(sum(spend_after - spend_before)) as imbalance
         /* saturation */
  from score group by plan_id
),
review as (
  select plan_id,
         case plan_id when 0 then 'Rebalance ±50%'
                      when 1 then 'Smaller moves ±10%'
                      else 'Platform count ±50%' end as plan,
         shifted, modeled, gains, losses,
         try_divide(losses, gains) as break_even,
         case when modeled <= 0 then 'Hold budget' else 'Test first' end as decision
         /* synthetic result */
  from totals cross join checks
  where ready and n = (select count_if(reliable) from campaign_economics)
    and imbalance <= 0.01 * n
)
