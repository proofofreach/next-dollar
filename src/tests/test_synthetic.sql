-- Tests on the synthetic sample: the pipeline must recover what was planted, and the optimizer must obey its rules.
-- Each statement returns one row and raises an error on failure, so a failed check fails the job.

-- 1. Booked share recovered per campaign (planted with +-10% daily noise).
select case when max(abs(c.booked_share - g.true_booked_share)) > 0.03
            then raise_error(concat('booked_share not recovered: max error ', cast(max(abs(c.booked_share - g.true_booked_share)) as string)))
            else 'pass: booked_share max error ' || cast(round(max(abs(c.booked_share - g.true_booked_share)), 4) as string) end as test_booked_share
from {{catalog}}.{{schema}}.campaign_economics c
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
where c.reliable;

-- 2. Response exponent recovered where the fit says it is usable (spend was varied at random in the sample).
select case when count(*) < 30 then raise_error(concat('too few fitted campaigns: ', cast(count(*) as string)))
            when percentile(abs(r.b - g.true_b), 0.5) > 0.05 then raise_error(concat('b median error too high: ', cast(percentile(abs(r.b - g.true_b), 0.5) as string)))
            when avg(case when g.true_b between r.b_low and r.b_high then 1.0 else 0 end) < 0.85 then raise_error('b intervals cover the truth less than 85% of the time')
            else concat('pass: ', cast(count(*) as string), ' fitted, median |b error| ', cast(round(percentile(abs(r.b - g.true_b), 0.5), 3) as string),
                        ', interval coverage ', cast(round(avg(case when g.true_b between r.b_low and r.b_high then 1.0 else 0 end), 2) as string)) end as test_response_fit
from {{catalog}}.{{schema}}.response_curves r
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
where r.status = 'fitted';

-- 3. Metric view totals match the table they are built on.
select case when abs(m.booked - t.booked) > 0.01 or abs(m.spend - t.spend) > 0.01
            then raise_error('metric view totals do not match campaign_daily')
            else 'pass: metric view totals match' end as test_metric_view
from (select MEASURE(`Booked Conversions`) as booked, MEASURE(`Spend`) as spend from {{catalog}}.{{schema}}.reconciliation_metrics) m
cross join (select sum(booked_conversions) as booked, sum(spend) as spend from {{catalog}}.{{schema}}.campaign_daily) t;

-- 4. Optimizer spends exactly the budget and respects the caps.
select case when abs(sum(spend_after) - sum(spend_before) - 0.1 * sum(spend_before)) > 0.01 * sum(spend_before)
            then raise_error('plan_budget does not spend the requested budget')
            when max(spend_after / spend_before) > 1.5 + 1e-3 or min(spend_after / spend_before) < 0.5 - 1e-3
            then raise_error('plan_budget breaks the 50-150% caps')
            else 'pass: budget spent within 1%, caps respected' end as test_optimizer_bounds
from (select * from {{catalog}}.{{schema}}.plan_budget(
        (select 0.1 * sum(spend) from {{catalog}}.{{schema}}.campaign_economics where reliable), 0.5, 1.5, 0.5, 'booked'));

-- 5. Optimizing on booked numbers never does worse on booked conversions than optimizing on platform numbers.
select case when s.conversions_lost_vs_booked_plan < -1
            then raise_error('platform-led plan beat the booked-led plan on booked conversions')
            else concat('pass: platform-led plan loses ', cast(s.conversions_lost_vs_booked_plan as string), ' booked conversions') end as test_objective
from {{catalog}}.{{schema}}.budget_summary(
       (select 0.1 * sum(spend) from {{catalog}}.{{schema}}.campaign_economics where reliable), 0.5, 1.5, 0.5, 'platform') s;

-- 6. Reference scenarios spend what they say: rebalance = same budget, next_10pct = +10%.
select case when max(abs(budget_after / budget_before - case scenario when 'next_10pct' then 1.1 else 1.0 end)) > 0.001
            then raise_error('scenario_summary budgets do not match their scenario')
            else 'pass: scenario budgets match (rebalance +0%, next_10pct +10%)' end as test_scenarios
from {{catalog}}.{{schema}}.scenario_summary;
