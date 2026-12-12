-- Core tests, run on every dataset. Each statement returns one row and raises an error on failure,
-- so a failed check fails the job. The pass message includes the measured value.

-- C1. Metric view totals equal sums over the mature rows of campaign_daily.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when abs(m.spend - t.spend) > 0.01 or abs(m.booked - t.booked) > 0.01 or abs(coalesce(m.val, 0) - t.val) > 0.01
            then raise_error(concat('C1 metric view totals do not match campaign_daily where mature: spend ', m.spend, ' vs ', t.spend,
                                    ', booked ', m.booked, ' vs ', t.booked, ', value ', m.val, ' vs ', t.val))
            else concat('C1 pass: metric view = mature campaign_daily (spend ', format_number(t.spend, 2), ', booked ', format_number(t.booked, 2),
                        ', value ', format_number(t.val, 2), ')') end as c1_metric_view
from (select MEASURE(`Spend`) as spend, MEASURE(`Booked Conversions`) as booked, MEASURE(`Booked Value`) as val
      from reconciliation_metrics) m
cross join (select sum(spend) as spend, sum(booked_conversions) as booked, sum(booked_value) as val
            from campaign_daily where mature) t;

-- C2. campaign_economics totals equal the mature rows; run_settings has one row; period_days = mature days with spend.
select case when abs(e.spend - t.spend) > 0.01 or abs(e.platform - t.platform) > 0.01 or abs(e.booked - t.booked) > 0.01 or abs(e.val - t.val) > 0.01
            then raise_error('C2 campaign_economics totals do not match the mature rows of campaign_daily')
            when r.n <> 1 then raise_error(concat('C2 run_settings has ', r.n, ' rows'))
            when r.period_days <> t.days then raise_error(concat('C2 period_days ', r.period_days, ' <> mature days with spend ', t.days))
            else concat('C2 pass: economics = mature rows; run_settings 1 row; period_days ', r.period_days) end as c2_economics
from (select sum(spend) spend, sum(platform_conversions) platform, sum(booked_conversions) booked, sum(booked_value) val
      from campaign_economics) e
cross join (select sum(spend) spend, sum(platform_conversions) platform, sum(booked_conversions) booked, sum(booked_value) val,
                   count(distinct date) filter (where spend > 0) days
            from campaign_daily where mature) t
cross join (select count(*) n, max(period_days) period_days from run_settings) r;

-- C3. plan_budget(extra_pct => 0.10) spends the budget and respects the caps.
select case when abs(sum(spend_after) / sum(spend_before) - 1.1) > 0.0005
            then raise_error(concat('C3 plan_budget spends ', sum(spend_after) / sum(spend_before), ' x current, expected 1.1'))
            when max(spend_after / spend_before) > 1.5 + 1e-3 or min(spend_after / spend_before) < 0.5 - 1e-3
            then raise_error('C3 plan_budget breaks the 50-150% caps')
            else concat('C3 pass: budget ratio ', round(sum(spend_after) / sum(spend_before), 5), ', scale ',
                        round(min(spend_after / spend_before), 4), ' to ', round(max(spend_after / spend_before), 4)) end as c3_budget_caps
from plan_budget(extra_pct => 0.10);

-- C4. Platform-led and primary plans cover the same campaigns and the same budget.
select case when p.n <> q.n then raise_error(concat('C4 platform plan has ', p.n, ' campaigns, primary plan ', q.n))
            when abs(p.sa / q.sa - 1) > 0.0001 or abs(p.sb / q.sb - 1) > 0.0001 then raise_error('C4 platform and primary plans spend different budgets')
            else concat('C4 pass: both plans cover ', p.n, ' campaigns and spend ', format_number(p.sa, 0), ' / ', format_number(q.sa, 0)) end as c4_same_scope
from (select count(*) n, sum(spend_before) sb, sum(spend_after) sa from plan_budget(extra_pct => 0.10, optimize_on => 'platform')) p
cross join (select count(*) n, sum(spend_before) sb, sum(spend_after) sa from plan_budget(extra_pct => 0.10)) q;

-- C5 and C6. Summary identities for the platform-led plan with 10% more budget.
select case when abs(gain_total - gain_from_rebalancing - gain_from_extra_budget) > 2
            then raise_error(concat('C5 gain_total ', gain_total, ' <> rebalancing ', gain_from_rebalancing, ' + extra ', gain_from_extra_budget))
            when abs(loss_vs_reference_plan - loss_at_current_budget - loss_from_extra_budget) > 2
            then raise_error(concat('C6 loss ', loss_vs_reference_plan, ' <> at current ', loss_at_current_budget, ' + extra ', loss_from_extra_budget))
            else concat('C5 C6 pass: gain ', format_number(gain_total, 0), ' = ', format_number(gain_from_rebalancing, 0), ' + ', format_number(gain_from_extra_budget, 0),
                        '; loss ', format_number(loss_vs_reference_plan, 0), ' = ', format_number(loss_at_current_budget, 0), ' + ', format_number(loss_from_extra_budget, 0)) end as c5_c6_identities
from budget_summary(extra_pct => 0.10, optimize_on => 'platform');

-- C7. The primary plan scored on the primary outcome has no loss and keeps all of its gain.
select case when abs(loss_vs_reference_plan) > 1 or abs(share_of_gain_kept - 1) > 0.0001
            then raise_error(concat('C7 primary plan: loss ', loss_vs_reference_plan, ', share kept ', share_of_gain_kept))
            else concat('C7 pass: loss ', loss_vs_reference_plan, ', share of gain kept ', share_of_gain_kept) end as c7_reference
from budget_summary(extra_pct => 0.10);

-- C8. No budget change: no gain from extra budget, same budget, no cost per extra conversion.
select case when abs(gain_from_extra_budget) > 1 or abs(budget_after - budget_before) > 1 or cost_per_extra_conversion is not null
            then raise_error(concat('C8 budget_summary(): extra gain ', gain_from_extra_budget, ', budget change ', budget_after - budget_before))
            else concat('C8 pass: extra gain ', gain_from_extra_budget, ', budget change ', budget_after - budget_before) end as c8_no_change
from budget_summary();

-- C9. The reference plan is never beaten on its own unit under the assumed curve.
select case when min(loss_vs_reference_plan + 0.0001 * reference_after) < 0
            then raise_error(concat('C9 platform plan beat the reference plan: min loss ', min(loss_vs_reference_plan)))
            else concat('C9 pass: platform-plan loss at b = 0.3 / 0.5 / 0.7: ', concat_ws(' / ', collect_list(format_number(loss_vs_reference_plan, 0)))) end as c9_reference_best
from (
  select 0.3 b, * from budget_summary(elasticity => 0.3, optimize_on => 'platform', extra_pct => 0.10)
  union all select 0.5, * from budget_summary(elasticity => 0.5, optimize_on => 'platform', extra_pct => 0.10)
  union all select 0.7, * from budget_summary(elasticity => 0.7, optimize_on => 'platform', extra_pct => 0.10)
  order by b
);

-- C10. scenario_summary budgets match the scenario; 18 rows when the primary outcome is value, 12 when booked.
select case when max(abs(s.budget_after / s.budget_before - case s.scenario when 'next_10pct' then 1.1 else 1.0 end)) > 0.001
            then raise_error('C10 scenario_summary budgets do not match their scenario')
            when count(*) <> case max(r.primary_outcome) when 'value' then 18 else 12 end
            then raise_error(concat('C10 scenario_summary has ', count(*), ' rows'))
            else concat('C10 pass: ', count(*), ' rows; budgets match (rebalance +0%, next_10pct +10%)') end as c10_scenarios
from scenario_summary s cross join run_settings r;

-- C11. Brief shape: seq unique and increasing from 1, seven sections in order (Last move is last), at least 14 rows, no NULL text.
select case when count(*) < 14 then raise_error(concat('C11 brief has ', count(*), ' rows'))
            when count(distinct seq) <> count(*) or min(seq) <> 1 or max(seq) <> count(*) then raise_error('C11 brief seq is not 1..n')
            when count_if(text is null) > 0 then raise_error('C11 brief has NULL text')
            when count_if(o < prev_o) > 0 then raise_error('C11 brief sections out of order')
            when count(distinct section) <> 7 then raise_error(concat('C11 brief has ', count(distinct section), ' sections'))
            when count_if(section = 'Last move') < 1 then raise_error('C11 brief has no Last move row')
            else concat('C11 pass: ', count(*), ' rows in 7 sections, in order') end as c11_brief_shape
from (
  select seq, text, section, o, lag(o, 1, 0) over (order by seq) as prev_o
  from (select seq, text, section,
               array_position(array('Decision', 'Expected gain', 'Largest moves', 'Pinned by caps', 'Caveats', 'Test before moving', 'Last move'), section) as o
        from budget_brief(extra_pct => 0.10))
);

-- C12. Brief numbers agree with budget_summary and plan_budget.
select case when abs(g.gv - s5.gain_total) > 2 or abs(g.gl - s3.gain_total) > 2 or abs(g.gh - s7.gain_total) > 2
            then raise_error(concat('C12 brief gain ', g.gv, ' / ', g.gl, ' / ', g.gh, ' vs summary ', s5.gain_total, ' / ', s3.gain_total, ' / ', s7.gain_total))
            when g.mx <> p.at_max or g.mn <> p.at_min
            then raise_error(concat('C12 brief caps ', g.mx, ' / ', g.mn, ' vs plan ', p.at_max, ' / ', p.at_min))
            else concat('C12 pass: gain ', format_number(g.gv, 0), ' (', format_number(g.gl, 0), ' to ', format_number(g.gh, 0), '); at_max ',
                        p.at_max, ', at_min ', p.at_min) end as c12_brief_numbers
from (select max(value) filter (where label = 'gain_total') gv, max(low) filter (where label = 'gain_total') gl,
             max(high) filter (where label = 'gain_total') gh,
             max(value) filter (where label = 'at_max') mx, max(value) filter (where label = 'at_min') mn
      from budget_brief(extra_pct => 0.10)) g
cross join (select gain_total from budget_summary(extra_pct => 0.10, elasticity => 0.5)) s5
cross join (select gain_total from budget_summary(extra_pct => 0.10, elasticity => 0.3)) s3
cross join (select gain_total from budget_summary(extra_pct => 0.10, elasticity => 0.7)) s7
cross join (select count_if(cap_status = 'at_max') at_max, count_if(cap_status = 'at_min') at_min from plan_budget(extra_pct => 0.10)) p;

-- C13. Brief test days follow the formula: N = greatest(14, ceil(15.68 * S^2 / L^2)), read after N + maturity_days.
select case when b.n_days <> x.n or b.read_after <> x.n + r.maturity_days
            then raise_error(concat('C13 brief test days ', b.n_days, ' / read after ', b.read_after, ' vs recomputed ', x.n, ' / ', x.n + r.maturity_days))
            else concat('C13 pass: test days ', x.n, ' (L ', format_number(x.l, 2), ', S ', format_number(x.s, 2), '), read after ', x.n + r.maturity_days) end as c13_test_days
from (select max(value) filter (where label = 'test_days') n_days, max(value) filter (where label = 'read_after_days') read_after
      from brief_next_10pct) b
cross join run_settings r
cross join (
  with p as (select * from plan_budget(extra_pct => 0.10)),
  st as (select * from run_settings),
  grp as (
    select p.campaign_id, case st.primary_outcome when 'value' then p.value_before else p.booked_before end as y0, p.spend_before, p.spend_after
    from p cross join st where p.spend_change > 1
    order by p.spend_change desc, p.campaign_id limit 5
  ),
  l as (select sum(y0 * (pow(spend_after / spend_before, 0.3) - 1)) / max(st.period_days) as l from grp cross join st),
  s as (
    select stddev_samp(y) as s from (
      select d.date, sum(case st.primary_outcome when 'value' then d.booked_value else d.booked_conversions end) as y
      from campaign_daily d cross join st
      where d.mature and d.date <= st.mature_through and d.campaign_id in (select campaign_id from grp)
      group by d.date)
  )
  select l.l, s.s, cast(greatest(14, ceil(15.68 * s.s * s.s / (l.l * l.l))) as int) as n from l cross join s
) x;

-- C14. Brief wording guard: no text calls a number real or true.
select case when count_if(text rlike '(?i)\\b(real|true)\\b') > 0
            then raise_error(concat('C14 brief text uses real or true: ', max(text) filter (where text rlike '(?i)\\b(real|true)\\b')))
            else concat('C14 pass: ', count(*), ' brief rows, none says real or true') end as c14_brief_wording
from budget_brief(extra_pct => 0.10);

-- C16. The stored scenarios (one batched budget_summary_many call) equal the live per-call function, column for column.
select case when n_diff <> 0 then raise_error(concat('C16 scenario_summary differs from budget_summary in ', n_diff, ' rows'))
            else 'C16 pass: scenario_summary rows (rebalance b 0.3 primary, next_10pct b 0.5 platform, next_10pct b 0.7 primary) = budget_summary' end as c16_batch
from (
  select count(*) as n_diff from (
    (select * except (scenario, elasticity) from scenario_summary
     where (scenario = 'rebalance' and elasticity = 0.3 and optimize_on = (select primary_outcome from run_settings))
        or (scenario = 'next_10pct' and elasticity = 0.5 and optimize_on = 'platform')
        or (scenario = 'next_10pct' and elasticity = 0.7 and optimize_on = (select primary_outcome from run_settings)))
    except all
    (select * from budget_summary(elasticity => 0.3)
     union all select * from budget_summary(elasticity => 0.5, optimize_on => 'platform', extra_pct => 0.10)
     union all select * from budget_summary(elasticity => 0.7, extra_pct => 0.10))
  )
);
