-- Decision brief: the plan as text rows a marketing leader can forward.
-- Plans at b = 0.5 and reports the range at b = 0.3 and 0.7. Elasticity is not an argument.
-- The score unit is the resolved optimize_on (booked or value). Labels come from run_settings.
-- Days-to-detect is rough: 15.68 = 2 x (1.96 + 0.84)^2 (5% two-sided, 80% power), independent days assumed.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- Money in brief text follows run_settings.currency: USD as $1,234; another ISO 4217 code as 1,234 EUR; none as 1,234.
-- The prefix and suffix are computed once (cur_pre, cur_suf in k). The math is currency-neutral; only the text changes.
create or replace function budget_brief(
  extra_budget DOUBLE DEFAULT 0     COMMENT 'Amount of spend to add (positive) or remove (negative), in run_settings.currency. 0 = rebalance the current budget.',
  max_scale    DOUBLE DEFAULT 1.5   COMMENT 'Largest allowed spend as a multiple of current spend. NULL = 1.5.',
  min_scale    DOUBLE DEFAULT 0.5   COMMENT 'Smallest allowed spend as a multiple of current spend. NULL = 0.5.',
  optimize_on  STRING DEFAULT NULL  COMMENT 'booked or value. Leave it out to use run_settings.primary_outcome. platform raises an error.',
  extra_pct    DOUBLE DEFAULT NULL  COMMENT 'Budget change as a share of current spend, e.g. 0.10 = add 10%. When set, it replaces extra_budget.',
  top_n        INT    DEFAULT 5     COMMENT 'Number of raises, cuts and test campaigns to list, 1 to 10.'
)
returns table (seq INT, section STRING, label STRING, text STRING, value DOUBLE, low DOUBLE, high DOUBLE)
comment 'Decision brief for a budget change: the decision, the expected gain with its range over b = 0.3 to 0.7, the largest moves, the campaigns pinned by caps, the caveats, a holdout test with rough days to detect, and the last accepted plan with its readout (Last move). Read the text rows in seq order.'
return
with st as (select * from run_settings),
k0 as (
  select st.*,
    case when lower(trim(coalesce(optimize_on, 'primary'))) in ('primary', 'null', '', 'none', 'default') then st.primary_outcome
         when lower(optimize_on) in ('booked', 'credited') then 'booked'
         when lower(optimize_on) in ('value', 'pipeline') then 'value'
         else raise_error('budget_brief plans on booked or value; optimize_on must be booked or value') end as unit,
    case when coalesce(top_n, 5) between 1 and 10 then coalesce(top_n, 5) else raise_error('top_n must be between 1 and 10') end as n_top,
    coalesce(min_scale, 0.5) as lo, coalesce(max_scale, 1.5) as hi,
    (select count(*) from campaign_economics) as n_all
  from st
),
k as (
  select k0.*,
    case when upper(currency) = 'USD' then '$' else '' end as cur_pre,
    case when upper(coalesce(currency, 'none')) in ('USD', 'NONE', '') then '' else concat(' ', upper(currency)) end as cur_suf,
    case unit when 'value' then value_label else booked_label end as u,
    concat(upper(substr(case unit when 'value' then value_label else booked_label end, 1, 1)),
           substr(case unit when 'value' then value_label else booked_label end, 2)) as u_cap
  from k0
),
pp as (
  select * from plan_budget_many(array(
    named_struct('plan_id', 5, 'extra_budget', extra_budget, 'elasticity', cast(0.5 as double), 'max_scale', max_scale,
                 'min_scale', min_scale, 'optimize_on', optimize_on, 'extra_pct', extra_pct),
    named_struct('plan_id', 3, 'extra_budget', extra_budget, 'elasticity', cast(0.3 as double), 'max_scale', max_scale,
                 'min_scale', min_scale, 'optimize_on', optimize_on, 'extra_pct', extra_pct),
    named_struct('plan_id', 7, 'extra_budget', extra_budget, 'elasticity', cast(0.7 as double), 'max_scale', max_scale,
                 'min_scale', min_scale, 'optimize_on', optimize_on, 'extra_pct', extra_pct),
    named_struct('plan_id', 0, 'extra_budget', cast(0 as double), 'elasticity', cast(0.5 as double), 'max_scale', max_scale,
                 'min_scale', min_scale, 'optimize_on', optimize_on, 'extra_pct', cast(null as double))))
),
-- One pass over the four plans: one row per campaign. pp is read once, so the plans are computed once.
pl as (
  select pp.campaign_id, any_value(pp.channel) as channel,
         max(pp.spend_before) filter (where plan_id = 5) as spend_before,
         max(pp.spend_after) filter (where plan_id = 5) as spend_after,
         max(pp.spend_change) filter (where plan_id = 5) as spend_change,
         max(pp.cap_status) filter (where plan_id = 5) as cap_status,
         max(case k.unit when 'value' then pp.value_before else pp.booked_before end) filter (where plan_id = 5) as y0,
         max(case k.unit when 'value' then pp.value_after else pp.booked_after end) filter (where plan_id = 5) as y5,
         max(case k.unit when 'value' then pp.value_after else pp.booked_after end) filter (where plan_id = 3) as y3,
         max(case k.unit when 'value' then pp.value_after else pp.booked_after end) filter (where plan_id = 7) as y7,
         max(case k.unit when 'value' then pp.value_after else pp.booked_after end) filter (where plan_id = 0) as yr,
         max(case when pp.spend_change > 1 then 1 when pp.spend_change < -1 then -1 else 0 end) filter (where plan_id = 5) as d5,
         max(case when pp.spend_change > 1 then 1 when pp.spend_change < -1 then -1 else 0 end) filter (where plan_id = 3) as d3,
         max(case when pp.spend_change > 1 then 1 when pp.spend_change < -1 then -1 else 0 end) filter (where plan_id = 7) as d7
  from pp cross join k
  group by pp.campaign_id
),
a as (
  -- Plan columns have at most 2 decimals; decimal sums are exact and do not depend on summation order.
  select cast(sum(cast(spend_before as decimal(38, 2))) as double) as sb, cast(sum(cast(spend_after as decimal(38, 2))) as double) as sa,
         cast(sum(cast(y0 as decimal(38, 1))) as double) as y_today, cast(sum(cast(y5 as decimal(38, 1))) as double) as y5s,
         cast(sum(cast(y3 as decimal(38, 1))) as double) as y3s, cast(sum(cast(y7 as decimal(38, 1))) as double) as y7s,
         cast(sum(cast(yr as decimal(38, 1))) as double) as yrs,
         count(*) as n_plan, count_if(cap_status = 'at_max') as n_max, count_if(cap_status = 'at_min') as n_min,
         cast(sum(cast(spend_before as decimal(38, 2))) filter (where cap_status <> 'inside') as double)
           / cast(sum(cast(spend_before as decimal(38, 2))) as double) as pinned_share,
         count_if(greatest(d3, d5, d7) <> least(d3, d5, d7)) as n_flip,
         collect_list(named_struct('campaign_id', campaign_id, 'channel', channel, 'spend_before', spend_before, 'spend_after', spend_after,
                                   'spend_change', spend_change, 'cap_status', cap_status, 'y0', y0)) as camps
  from pl
),
a2 as (
  select a.*,
    slice(array_sort(filter(camps, x -> x.spend_change > 1),
                     (l, r) -> case when l.spend_change > r.spend_change then -1 when l.spend_change < r.spend_change then 1
                                    when l.campaign_id < r.campaign_id then -1 when l.campaign_id > r.campaign_id then 1 else 0 end), 1, k.n_top) as raises,
    slice(array_sort(filter(camps, x -> x.spend_change < -1),
                     (l, r) -> case when l.spend_change < r.spend_change then -1 when l.spend_change > r.spend_change then 1
                                    when l.campaign_id < r.campaign_id then -1 when l.campaign_id > r.campaign_id then 1 else 0 end), 1, k.n_top) as cuts,
    array_sort(array_distinct(transform(camps, x -> x.channel))) as channels
  from a cross join k
),
a3 as (select a2.*, transform(raises, x -> x.campaign_id) as grp_ids from a2),
-- Daily standard deviation of the test group's score, over the mature days. The aggregated row is carried along.
dd as (
  select d.date, sum(case k.unit when 'value' then d.booked_value else d.booked_conversions end) as y, any_value(struct(a3.*)) as a
  from a3 cross join k
  left join campaign_daily d on d.mature and d.date <= k.mature_through and array_contains(a3.grp_ids, d.campaign_id)
  group by d.date
),
fin as (select any_value(a) as a, stddev_samp(y) as s from dd),
m as (
  select k.*, fin.a.*, fin.s,
         fin.a.sa - fin.a.sb as x, (fin.a.sa - fin.a.sb) / fin.a.sb as x_pct,
         round(fin.a.y5s - fin.a.y_today, 0) as g5, round(fin.a.y3s - fin.a.y_today, 0) as g3, round(fin.a.y7s - fin.a.y_today, 0) as g7,
         round(fin.a.y5s - fin.a.yrs, 0) as ge, round(fin.a.yrs - fin.a.y_today, 0) as gr,
         size(fin.a.raises) as n_grp,
         concat_ws(', ', array_sort(fin.a.grp_ids)) as names,
         cast(aggregate(fin.a.raises, cast(0 as decimal(38, 2)), (acc, x) -> acc + cast(x.spend_change as decimal(38, 2))) as double) / k.period_days as extra_per_day,
         aggregate(fin.a.raises, cast(0 as double), (acc, x) -> acc + x.y0 * (pow(x.spend_after / x.spend_before, 0.3) - 1)) / k.period_days as lift,
         aggregate(fin.a.raises, cast(0 as double), (acc, x) -> acc + x.y0) / k.period_days as base_per_day
  from fin cross join k
),
f as (
  select m.*,
    cast(greatest(14, ceil(15.68 * s * s / (lift * lift))) as int) as n_days,
    case when unit = 'value' then concat(case when g3 < 0 then '-' else '' end, cur_pre, format_number(abs(g3), 0), cur_suf) else format_number(g3, 0) end as g3_txt,
    case when unit = 'value' then concat(case when g7 < 0 then '-' else '' end, cur_pre, format_number(abs(g7), 0), cur_suf) else format_number(g7, 0) end as g7_txt,
    case when unit = 'value' then concat(case when abs(ge) < 0 then '-' else '' end, cur_pre, format_number(abs(abs(ge)), 0), cur_suf) else format_number(abs(ge), 0) end as ge_txt,
    case when unit = 'value' then concat(case when abs(gr) < 0 then '-' else '' end, cur_pre, format_number(abs(abs(gr)), 0), cur_suf) else format_number(abs(gr), 0) end as gr_txt,
    case when unit = 'value' then concat(case when lift < 0 then '-' else '' end, cur_pre, format_number(abs(lift), 0), cur_suf) else format_number(lift, 0) end as lift_txt,
    case when unit = 'value' then concat(case when s < 0 then '-' else '' end, cur_pre, format_number(abs(s), 0), cur_suf) else format_number(s, 0) end as s_txt
  from m
),
-- Last move: the newest accepted plan (src/loop/10_loop.sql), its status, predicted against measured, and the claim scope.
lm as (
  select r.*, st.booked_label as bl
  from plan_readout r cross join (select booked_label from run_settings) st
  where r.plan_id = (select max_by(plan_id, accepted_at) from plan_ledger where status = 'accepted')
    and r.read_type in ('booked', 'observational')
),
lm_rows as (
  select 7 as o1, 0 as o2, 'Last move' as section, 'plan' as label,
         concat('The plan of ', cast(to_date(accepted_at) as string), ', accepted by ', accepted_by,
                coalesce(concat(' (decided by ', decided_by, ')'), ''), ', predicted ',
                case when predicted_change >= 0 then '+' else '' end, format_number(predicted_change, 0), ' ', bl, ' for the campaigns that moved (range ',
                format_number(predicted_low, 0), ' to ', format_number(predicted_high, 0), ' at b = 0.3 to 0.7).') as text,
         predicted_change as value, predicted_low as low, predicted_high as high
  from lm
  union all
  select 7, 1, 'Last move', 'status', concat('Status: ', status, '. ', text), b, b_low, b_high from lm
  union all
  select 7, 2, 'Last move', 'measured',
         concat(initcap(bl), ' changed by ', case when measured_change >= 0 then '+' else '' end, format_number(measured_change, 0), ' (range ',
                format_number(measured_low, 0), ' to ', format_number(measured_high, 0), '), compared with ',
                case when read_type = 'observational' then 'their own baseline' else 'the half that was held' end, '.'),
         measured_change, measured_low, measured_high
  from lm where status in ('read', 'not_enough_power')
  union all
  select 7, 3, 'Last move', 'claim_scope', claim_scope, cast(null as double), cast(null as double), cast(null as double) from lm
  union all
  select 7, 0, 'Last move', 'none', 'No plan accepted yet. Accept one in the Company setup notebook.', cast(null as double), cast(null as double), cast(null as double)
  where not exists (select 1 from lm)
),
rows as (
  select concat(
    -- Decision
    array(named_struct('o1', 1, 'o2', 0, 'section', 'Decision', 'label', 'budget',
      'text', concat(case when x > 1 then concat('Add ', concat(case when x < 0 then '-' else '' end, cur_pre, format_number(abs(x), 0), cur_suf), ' (+', format_number(100 * x_pct, 1), '%) to the ', period_days, '-day budget of ', concat(case when sb < 0 then '-' else '' end, cur_pre, format_number(abs(sb), 0), cur_suf), '.')
                          when x < -1 then concat('Cut ', concat(case when -x < 0 then '-' else '' end, cur_pre, format_number(abs(-x), 0), cur_suf), ' (-', format_number(-100 * x_pct, 1), '%) from the ', period_days, '-day budget of ', concat(case when sb < 0 then '-' else '' end, cur_pre, format_number(abs(sb), 0), cur_suf), '.')
                          else concat('Keep the ', period_days, '-day budget of ', concat(case when sb < 0 then '-' else '' end, cur_pre, format_number(abs(sb), 0), cur_suf), ' and rebalance it.') end,
                     ' Plan on ', u, '. Each campaign stays within ', format_number(100 * lo, 0), '% to ', format_number(100 * hi, 0), '% of current spend.'),
      'value', cast(round(x, 0) as double), 'low', cast(null as double), 'high', cast(null as double))),
    -- Expected gain
    array(named_struct('o1', 2, 'o2', 0, 'section', 'Expected gain', 'label', 'gain_total',
      'text', concat(u_cap, case when g5 < 0 then ': down ' else ': up ' end,
                     case when unit = 'value' then concat(case when abs(g5) < 0 then '-' else '' end, cur_pre, format_number(abs(abs(g5)), 0), cur_suf) else format_number(abs(g5), 0) end,
                     ' (', case when g5 < 0 then '-' else '+' end, format_number(abs(100 * g5 / y_today), 1), '%) at b = 0.5. Range: ',
                     g3_txt, ' (b = 0.3) to ', g7_txt, ' (b = 0.7).'),
      'value', cast(g5 as double), 'low', cast(g3 as double), 'high', cast(g7 as double))),
    filter(array(named_struct('o1', 2, 'o2', 1, 'section', 'Expected gain', 'label', 'gain_from_extra_budget',
      'text', concat('The budget change alone ', case when ge < 0 then 'removes ' else 'adds ' end, ge_txt,
                     '. Rebalancing the current budget ', case when gr < 0 then 'removes ' else 'adds ' end, gr_txt, '.'),
      'value', cast(ge as double), 'low', cast(gr as double), 'high', cast(null as double))), r -> abs(x) > 1),
    -- Largest moves: channels (largest absolute change first), raises, cuts
    transform(
      array_sort(transform(channels, ch -> named_struct('channel', ch,
                   'chg', cast(aggregate(filter(camps, x -> x.channel = ch), cast(0 as decimal(38, 2)), (acc, x) -> acc + cast(x.spend_change as decimal(38, 2))) as double),
                   'sb', cast(aggregate(filter(camps, x -> x.channel = ch), cast(0 as decimal(38, 2)), (acc, x) -> acc + cast(x.spend_before as decimal(38, 2))) as double))),
                 (l, r) -> case when abs(l.chg) > abs(r.chg) then -1 when abs(l.chg) < abs(r.chg) then 1 else 0 end),
      (c, i) -> named_struct('o1', 3, 'o2', i, 'section', 'Largest moves', 'label', 'channel',
        'text', concat(c.channel, ': ', case when c.chg < 0 then '-' else '+' end, concat(case when abs(c.chg) < 0 then '-' else '' end, cur_pre, format_number(abs(abs(c.chg)), 0), cur_suf),
                       ' (', case when c.chg < 0 then '-' else '+' end, format_number(abs(100 * c.chg / c.sb), 1), '% of its spend).'),
        'value', cast(c.chg as double), 'low', cast(null as double), 'high', cast(null as double))),
    transform(raises, (c, i) -> named_struct('o1', 3, 'o2', 100 + i, 'section', 'Largest moves', 'label', 'raise',
      'text', concat('Raise ', c.campaign_id, ' (', c.channel, ') by ', concat(case when c.spend_change < 0 then '-' else '' end, cur_pre, format_number(abs(c.spend_change), 0), cur_suf), ' to ', concat(case when c.spend_after < 0 then '-' else '' end, cur_pre, format_number(abs(c.spend_after), 0), cur_suf),
                     ' (+', format_number(100 * c.spend_change / c.spend_before, 1), '%).', case when c.cap_status = 'at_max' then ' At the cap.' else '' end),
      'value', cast(c.spend_change as double), 'low', cast(null as double), 'high', cast(null as double))),
    transform(cuts, (c, i) -> named_struct('o1', 3, 'o2', 200 + i, 'section', 'Largest moves', 'label', 'cut',
      'text', concat('Cut ', c.campaign_id, ' (', c.channel, ') by ', concat(case when -c.spend_change < 0 then '-' else '' end, cur_pre, format_number(abs(-c.spend_change), 0), cur_suf), ' to ', concat(case when c.spend_after < 0 then '-' else '' end, cur_pre, format_number(abs(c.spend_after), 0), cur_suf),
                     ' (-', format_number(-100 * c.spend_change / c.spend_before, 1), '%).', case when c.cap_status = 'at_min' then ' At the floor.' else '' end),
      'value', cast(c.spend_change as double), 'low', cast(null as double), 'high', cast(null as double))),
    -- Pinned by caps
    array(
      named_struct('o1', 4, 'o2', 0, 'section', 'Pinned by caps', 'label', 'at_max', 'text', concat(n_max, ' campaigns sit at the upper cap.'),
                   'value', cast(n_max as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 4, 'o2', 1, 'section', 'Pinned by caps', 'label', 'at_min', 'text', concat(n_min, ' campaigns sit at the lower cap.'),
                   'value', cast(n_min as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 4, 'o2', 2, 'section', 'Pinned by caps', 'label', 'pinned_spend_share',
                   'text', concat('Pinned campaigns hold ', format_number(100 * coalesce(pinned_share, 0), 1), '% of spend. For them the caps set the amount, not the data.'),
                   'value', cast(coalesce(pinned_share, 0) as double), 'low', cast(null as double), 'high', cast(null as double))),
    -- Caveats
    array(
      named_struct('o1', 5, 'o2', 0, 'section', 'Caveats', 'label', 'attribution',
                   'text', 'Booked numbers are your own attribution. They are not proven incrementality.',
                   'value', cast(null as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 5, 'o2', 1, 'section', 'Caveats', 'label', 'curve',
                   'text', concat('The curve is assumed, not measured. One b applies to every campaign, so the plan ranks campaigns by average ', u,
                                  ' per unit of spend. ', n_flip, ' of ', n_plan, ' campaigns change direction between b = 0.3 and 0.7.'),
                   'value', cast(n_flip as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 5, 'o2', 2, 'section', 'Caveats', 'label', 'saturation',
                   'text', 'If your best campaigns are close to saturation, this plan gives them too much. On synthetic data that case lost money. See docs/truth-scoring.md.',
                   'value', cast(null as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 5, 'o2', 3, 'section', 'Caveats', 'label', 'coverage',
                   'text', concat('The plan covers ', n_plan, ' of ', n_all, ' campaigns (30 or more ', booked_label, '). Numbers are for ', period_days,
                                  ' days ending ', cast(mature_through as string), '.',
                                  case when maturity_days > 0 then concat(' The newest ', maturity_days, ' days are left out because their booked outcomes are not complete.') else '' end),
                   'value', cast(n_plan as double), 'low', cast(null as double), 'high', cast(n_all as double))),
    -- Test before moving
    filter(array(
      named_struct('o1', 6, 'o2', 0, 'section', 'Test before moving', 'label', 'test_group',
                   'text', concat('Separate test idea: ', names, '. Raising only these campaigns adds ', concat(case when extra_per_day < 0 then '-' else '' end, cur_pre, format_number(abs(extra_per_day), 0), cur_suf),
                                  ' a day. Check the extra budget first. This differs from the staged plan.'),
                   'value', cast(extra_per_day as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 6, 'o2', 1, 'section', 'Test before moving', 'label', 'expected_lift',
                   'text', concat('Expected lift at b = 0.3: ', lift_txt, ' ', u, ' a day (+', format_number(100 * lift / base_per_day, 1),
                                  '%). The group\'s daily standard deviation is ', s_txt, '.'),
                   'value', cast(lift as double), 'low', cast(null as double), 'high', cast(s as double)),
      named_struct('o1', 6, 'o2', 2, 'section', 'Test before moving', 'label', 'test_days',
                   'text', concat('About ', n_days, ' days of test to detect that lift (5% two-sided, 80% power).',
                                  case when n_days > 90 then ' That is too slow. Test a larger move or more campaigns.' else '' end),
                   'value', cast(n_days as double), 'low', cast(null as double), 'high', cast(null as double)),
      named_struct('o1', 6, 'o2', 3, 'section', 'Test before moving', 'label', 'read_after_days',
                   'text', case when maturity_days > 0
                                then concat('Booked outcomes need ', maturity_days, ' more days to mature. Read the result after about ', n_days + maturity_days, ' days.')
                                else concat('Read the result after about ', n_days + maturity_days, ' days.') end,
                   'value', cast(n_days + maturity_days as double), 'low', cast(maturity_days as double), 'high', cast(null as double)),
      named_struct('o1', 6, 'o2', 4, 'section', 'Test before moving', 'label', 'rule',
                   'text', 'This rough estimate assumes independent days and no other changes. A positive count alone cannot justify scaling. Compare against a holdout and check the uncertainty before acting.',
                   'value', cast(null as double), 'low', cast(null as double), 'high', cast(null as double))), r -> n_grp > 0),
    filter(array(
      named_struct('o1', 6, 'o2', 0, 'section', 'Test before moving', 'label', 'none',
                   'text', 'The plan raises no campaign. There is nothing to test.',
                   'value', cast(null as double), 'low', cast(null as double), 'high', cast(null as double))), r -> n_grp = 0),
    -- Last move
    (select collect_list(named_struct('o1', o1, 'o2', o2, 'section', section, 'label', label, 'text', text,
                                      'value', cast(value as double), 'low', cast(low as double), 'high', cast(high as double))) from lm_rows)
  ) as r
  from f
),
flat as (select inline(r) from rows)
select cast(row_number() over (order by o1, o2) as int) as seq, section, label, text, value, low, high
from flat;
