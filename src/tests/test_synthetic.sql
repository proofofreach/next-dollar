-- Tests on the synthetic B2B sample: the pipeline must recover what was planted, detect the planted trap,
-- honor the maturity cutoff, and the truth scoring must behave as documented (including the case where the method fails).
-- Each statement returns one row and raises an error on failure. The pass message includes the measured value.

-- S1. Lead-to-SAO share recovered per reliable campaign.
select case when max(abs(c.booked_share / g.true_booked_share - 1)) > 0.05
            then raise_error(concat('S1 booked_share not recovered: max relative error ', max(abs(c.booked_share / g.true_booked_share - 1))))
            else concat('S1 pass: booked_share max relative error ', round(max(abs(c.booked_share / g.true_booked_share - 1)), 4)) end as s1_booked_share
from {{catalog}}.{{schema}}.campaign_economics c
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
where c.reliable;

-- S2. Pipeline per SAO recovered per reliable campaign.
select case when max(abs(c.value_per_booked / g.true_value_per_booked - 1)) > 0.06
            then raise_error(concat('S2 value_per_booked not recovered: max relative error ', max(abs(c.value_per_booked / g.true_value_per_booked - 1))))
            else concat('S2 pass: pipeline per SAO max relative error ', round(max(abs(c.value_per_booked / g.true_value_per_booked - 1)), 4)) end as s2_value_per_booked
from {{catalog}}.{{schema}}.campaign_economics c
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
where c.reliable;

-- S3. Response exponent recovered where the fit says it is usable (spend was varied at random in the sample).
select case when count(*) < 60 then raise_error(concat('S3 too few fitted campaigns: ', count(*)))
            when percentile(abs(r.b - g.true_b), 0.5) > 0.05 then raise_error(concat('S3 b median error too high: ', percentile(abs(r.b - g.true_b), 0.5)))
            when avg(case when g.true_b between r.b_low and r.b_high then 1.0 else 0 end) < 0.85 then raise_error('S3 b intervals cover the planted b less than 85% of the time')
            else concat('S3 pass: ', count(*), ' fitted, median |b error| ', round(percentile(abs(r.b - g.true_b), 0.5), 3),
                        ', interval coverage ', round(avg(case when g.true_b between r.b_low and r.b_high then 1.0 else 0 end), 2)) end as s3_response_fit
from {{catalog}}.{{schema}}.response_curves r
join {{catalog}}.{{schema}}.sample_ground_truth g using (campaign_id)
where r.status = 'fitted';

-- S4. Maturity: 135 mature days; the newest 45 days show a much lower lead-to-SAO share because SAOs have not arrived yet.
select case when r.period_days <> 135 then raise_error(concat('S4 period_days ', r.period_days, ', expected 135'))
            when d.immature >= 0.6 * d.mature then raise_error(concat('S4 immature share ', d.immature, ' not below 0.6 x mature share ', d.mature))
            else concat('S4 pass: period_days 135; lead-to-SAO share ', round(d.immature, 4), ' (newest 45 days) against ', round(d.mature, 4), ' (mature)') end as s4_maturity
from {{catalog}}.{{schema}}.run_settings r
cross join (select sum(booked_conversions) filter (where mature) / sum(platform_conversions) filter (where mature) as mature,
                   sum(booked_conversions) filter (where not mature) / sum(platform_conversions) filter (where not mature) as immature
            from {{catalog}}.{{schema}}.campaign_daily) d;

-- S5. Trap, channel level: Content Syndication has the cheapest leads and the least pipeline per dollar, by a wide margin.
select case when max_by(channel, -cpl) <> 'Content Syndication' then raise_error(concat('S5 cheapest leads: ', max_by(channel, -cpl)))
            when max_by(channel, -vpd) <> 'Content Syndication' then raise_error(concat('S5 least pipeline per dollar: ', max_by(channel, -vpd)))
            when min(vpd) > 0.5 * min(vpd) filter (where channel <> 'Content Syndication')
            then raise_error(concat('S5 Content Syndication pipeline per dollar ', min(vpd), ' not below half of the next lowest'))
            else concat('S5 pass: Content Syndication cost per lead ', round(min(cpl), 2), ', pipeline per dollar ', round(min(vpd), 2),
                        ' against ', round(min(vpd) filter (where channel <> 'Content Syndication'), 2), ' for the next lowest') end as s5_trap_channel
from (select `Channel` as channel, MEASURE(`CPA Platform`) as cpl, MEASURE(`Value per Dollar`) as vpd
      from {{catalog}}.{{schema}}.reconciliation_metrics group by all);

-- S6. Trap, plan level: planned on pipeline, Content Syndication is cut to the floor; planned on leads, it is raised to the cap.
select case when v.at_min < 12 or v.raised > 0 then raise_error(concat('S6 value plan: CS at_min ', v.at_min, ', raised ', v.raised))
            when p.at_max < 12 or p.cut > 0 then raise_error(concat('S6 platform plan: CS at_max ', p.at_max, ', cut ', p.cut))
            else concat('S6 pass: reliable Content Syndication campaigns at the floor when planned on pipeline: ', v.at_min,
                        '; at the cap when planned on leads: ', p.at_max) end as s6_trap_plan
from (select count_if(cap_status = 'at_min') at_min, count_if(spend_change > 1) raised
      from {{catalog}}.{{schema}}.plan_budget(extra_pct => 0.10, optimize_on => 'value') where channel = 'Content Syndication') v
cross join (select count_if(cap_status = 'at_max') at_max, count_if(spend_change < -1) cut
      from {{catalog}}.{{schema}}.plan_budget(extra_pct => 0.10, optimize_on => 'platform') where channel = 'Content Syndication') p;

-- S7. Trap, summary: planning on leads loses pipeline against today, and the loss exists before any new money.
select case when loss_vs_reference_plan not between 60000000 and 85000000 or gain_total >= 0 or share_of_gain_kept >= 0 or loss_from_extra_budget >= 0
            then raise_error(concat('S7 platform plan: loss ', loss_vs_reference_plan, ', gain ', gain_total, ', share kept ', share_of_gain_kept,
                                    ', loss from extra budget ', loss_from_extra_budget))
            else concat('S7 pass: planned on leads, +10%: loss vs pipeline plan ', format_number(loss_vs_reference_plan, 0), ', gain ', format_number(gain_total, 0),
                        ', share of gain kept ', share_of_gain_kept, ', loss from extra budget ', format_number(loss_from_extra_budget, 0)) end as s7_trap_summary
from {{catalog}}.{{schema}}.budget_summary(extra_pct => 0.10, optimize_on => 'platform');

-- S8. Oracle feasibility: each world and scenario spends the budget within the caps.
select case when max(abs(o.total / (c.total * case o.scenario when 'next_10pct' then 1.1 else 1.0 end) - 1)) > 0.0001
            then raise_error('S8 oracle does not spend the budget')
            when min(o.min_scale) < 0.5 - 1e-6 or max(o.max_scale) > 1.5 + 1e-6 then raise_error('S8 oracle breaks the caps')
            else concat('S8 pass: oracle spends the budget in all ', count(*), ' cells; scale ', round(min(o.min_scale), 4), ' to ', round(max(o.max_scale), 4)) end as s8_oracle_feasible
from (select o.world, o.scenario, sum(o.spend_after) total, min(o.spend_after / c.s0) min_scale, max(o.spend_after / c.s0) max_scale
      from {{catalog}}.{{schema}}.truth_oracle o join {{catalog}}.{{schema}}.sample_truth_curves c using (world, campaign_id) group by all) o
join (select world, sum(s0) total from {{catalog}}.{{schema}}.sample_truth_curves group by world) c using (world);

-- S9. The oracle is best: no scored plan beats it under the hidden curve.
select case when min(outcome_oracle - outcome_plan + 0.0001 * outcome_today) < 0
            then raise_error(concat('S9 a plan beat the oracle by ', -min(outcome_oracle - outcome_plan)))
            else concat('S9 pass: oracle >= every plan in every world and scenario (min margin ', format_number(min(outcome_oracle - outcome_plan), 0), ')') end as s9_oracle_best
from {{catalog}}.{{schema}}.truth_scores;

-- S10. Oracle optimality: campaigns strictly inside the caps share one marginal value.
select case when max(ratio) > 1.01 then raise_error(concat('S10 oracle marginal values differ by a factor ', max(ratio)))
            else concat('S10 pass: max / min marginal value inside the caps <= ', round(max(ratio), 5)) end as s10_oracle_optimal
from (
  select o.world, o.scenario, max(mv) / min(mv) as ratio
  from (
    select o.world, o.scenario,
           case c.curve when 'power' then c.b * c.v0 / c.s0 * pow(o.spend_after / c.s0, c.b - 1)
                else c.v0 * (1 + c.kappa) * c.kappa * c.s0 / pow(c.kappa * c.s0 + o.spend_after, 2) end as mv
    from {{catalog}}.{{schema}}.truth_oracle o join {{catalog}}.{{schema}}.sample_truth_curves c using (world, campaign_id)
    where o.spend_after / c.s0 between 0.501 and 1.499
  ) o
  group by all
);

-- S11. Calibration: when the hidden curve is exactly the assumed one, the shipped plan matches the oracle.
select case when min(share_of_attainable_gain) < 0.995
            then raise_error(concat('S11 calibration share ', min(share_of_attainable_gain)))
            else concat('S11 pass: power_b05, value_led b = 0.5: share of attainable gain ', concat_ws(' / ', collect_list(concat(scenario, ' ', share_of_attainable_gain)))) end as s11_calibration
from {{catalog}}.{{schema}}.truth_scores
where world = 'power_b05' and plan = 'value_led' and assumed_b = 0.5;

-- S12. Default world (right shape, b differs per campaign): the shipped plan keeps most of the attainable gain.
select case when r < 0.80 or n < 0.88 then raise_error(concat('S12 power_mixed_b value_led: rebalance ', r, ', next_10pct ', n))
            else concat('S12 pass: power_mixed_b, value_led b = 0.5: rebalance ', r, ', next_10pct ', n) end as s12_default_world
from (select max(share_of_attainable_gain) filter (where scenario = 'rebalance') r, max(share_of_attainable_gain) filter (where scenario = 'next_10pct') n
      from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and plan = 'value_led' and assumed_b = 0.5);

-- S13. Trap under the hidden curve: planning on leads is worse than doing nothing, and far below planning on pipeline.
select case when p >= 0 or p > v - 1.0 then raise_error(concat('S13 power_mixed_b rebalance: platform_led ', p, ', value_led ', v))
            else concat('S13 pass: power_mixed_b rebalance: platform_led ', p, ' against value_led ', v) end as s13_trap_truth
from (select max(share_of_attainable_gain) filter (where plan = 'platform_led') p,
             max(share_of_attainable_gain) filter (where plan = 'value_led' and assumed_b = 0.5) v
      from {{catalog}}.{{schema}}.truth_scores where world = 'power_mixed_b' and scenario = 'rebalance');

-- S14. The stress case stays a stress case: when the most efficient campaigns are the most saturated, the method fails.
select case when r >= 0 or n >= 0.60 or n >= pr
            then raise_error(concat('S14 hill_saturated_winners: rebalance ', r, ', next_10pct ', n, ', pro_rata ', pr))
            else concat('S14 pass: hill_saturated_winners, value_led b = 0.5: rebalance ', r, ' (below today), next_10pct ', n, ' against pro_rata ', pr) end as s14_stress
from (select max(share_of_attainable_gain) filter (where scenario = 'rebalance' and plan = 'value_led' and assumed_b = 0.5) r,
             max(share_of_attainable_gain) filter (where scenario = 'next_10pct' and plan = 'value_led' and assumed_b = 0.5) n,
             max(share_of_attainable_gain) filter (where scenario = 'next_10pct' and plan = 'pro_rata') pr
      from {{catalog}}.{{schema}}.truth_scores where world = 'hill_saturated_winners');

-- S15. Mild stress: saturation unrelated to efficiency costs some of the gain.
select case when r not between 0.60 and 0.85 or n not between 0.75 and 0.95
            then raise_error(concat('S15 hill_random value_led: rebalance ', r, ', next_10pct ', n))
            else concat('S15 pass: hill_random, value_led b = 0.5: rebalance ', r, ', next_10pct ', n) end as s15_mild_stress
from (select max(share_of_attainable_gain) filter (where scenario = 'rebalance') r, max(share_of_attainable_gain) filter (where scenario = 'next_10pct') n
      from {{catalog}}.{{schema}}.truth_scores where world = 'hill_random' and plan = 'value_led' and assumed_b = 0.5);
