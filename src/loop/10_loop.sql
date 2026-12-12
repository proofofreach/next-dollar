-- The value loop (docs/value-loop.md): the plan ledger, the list the team applies, and the readout. The build runs this
-- file as the value_loop task, after planner and before brief. It creates two persistent tables (if they do not exist)
-- and views only, so the install pays only their creation. No AI.
--
-- plan_ledger, plan_ledger_lines  one row per accepted plan and one per campaign of it. Persistent: create table if not
--                                 exists only. src/loop/15_accept.sql inserts a plan; src/loop/16_cancel.sql cancels one.
-- plan_stage                      the staged plan a person accepts (a table function).
-- plan_to_execute                 the newest accepted plan: each campaign with its current and new daily spend, and its arm.
-- readout_estimate                the estimator (a table function, so tests can feed it hand-made rows).
-- plan_readout_lines              per plan, read type and campaign: arm, scales, counts before and after, base, difference.
-- plan_readout                    per plan and read type: status, compliance, measured b with its interval, predicted and
--                                 measured change, verdict, claim_scope.
-- response_evidence               the pooled b of every booked read.
-- The views read the current campaign_daily. If the CRM restates old data, an old readout moves.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create table if not exists plan_ledger (
  plan_id STRING NOT NULL COMMENT 'A UUID.',
  accepted_at TIMESTAMP NOT NULL COMMENT 'When the plan was accepted.',
  accepted_by STRING NOT NULL COMMENT 'current_user() of the person who accepted it (a workspace login).',
  decided_by STRING COMMENT 'Free text: who made the decision.',
  note STRING COMMENT 'Free text.',
  status STRING NOT NULL COMMENT 'accepted or cancelled.',
  cancelled_by STRING COMMENT 'current_user() of the person who cancelled it.',
  cancelled_at TIMESTAMP COMMENT 'When it was cancelled.',
  extra_budget DOUBLE COMMENT 'plan_budget argument.',
  extra_pct DOUBLE COMMENT 'plan_budget argument. 0 = rebalance.',
  elasticity DOUBLE COMMENT 'plan_budget argument: the assumed b.',
  max_scale DOUBLE COMMENT 'plan_budget argument.',
  min_scale DOUBLE COMMENT 'plan_budget argument.',
  optimize_on STRING COMMENT 'plan_budget argument, resolved: booked, value or platform.',
  holdout_share DOUBLE COMMENT '0.5 = the moved campaigns were split into move_now and hold; 0 = no holdout.',
  as_of_date DATE COMMENT 'run_settings.as_of_date of the build the plan was made on.',
  baseline_start DATE COMMENT 'First day of the baseline window B (the mature window of that build).',
  baseline_end DATE COMMENT 'Last day of B (mature_through).',
  baseline_days INT COMMENT 'Calendar days in B.',
  maturity_days INT COMMENT 'maturity_days of that build.',
  effective_from DATE COMMENT 'First day of the evaluation window E.',
  eval_days INT COMMENT 'Days in E.',
  read_after DATE COMMENT 'The last day of E plus maturity_days: the booked read is possible from this data date on.',
  predicted_change_b03 DOUBLE COMMENT 'Predicted change in booked conversions of the staged plan (move_now half) at b = 0.3.',
  predicted_change_b05 DOUBLE COMMENT 'The same at b = 0.5.',
  predicted_change_b07 DOUBLE COMMENT 'The same at b = 0.7.'
)
comment 'One row per accepted plan: when, by whom, the arguments and the baseline. Persistent. The only update is a cancel (src/loop/16_cancel.sql).';

create table if not exists plan_ledger_lines (
  plan_id STRING NOT NULL,
  campaign_id STRING NOT NULL,
  channel STRING,
  direction STRING COMMENT 'raise, cut or none (planned scale within 5% of 1).',
  arm STRING COMMENT 'move_now (apply now), hold (the comparison half; keep its spend) or unchanged.',
  spend_before DOUBLE COMMENT 'Spend in B.',
  planned_spend_after DOUBLE COMMENT 'Spend in B scaled by the full plan (plan_budget spend_after).',
  target_scale DOUBLE COMMENT 'The planned scale for move_now, 1 for the others.',
  spend_per_day0 DOUBLE COMMENT 'Spend per day in B.',
  booked0 DOUBLE COMMENT 'Booked conversions in B.',
  value0 DOUBLE COMMENT 'Booked value in B.',
  platform0 DOUBLE COMMENT 'Platform conversions in B.',
  predicted_b03 DOUBLE COMMENT 'Predicted booked conversions in B-length time at the target scale, b = 0.3.',
  predicted_b05 DOUBLE COMMENT 'The same at b = 0.5.',
  predicted_b07 DOUBLE COMMENT 'The same at b = 0.7.'
)
comment 'One row per campaign of each accepted plan, with its arm and its baseline. Persistent: a rebuild does not change it.';

-- The staged plan: plan_budget(0, 0.5, 1.5, 0.5, primary outcome, extra_pct), the defaults of the stored rebalance_plan.
-- A campaign moves when its planned scale differs from 1 by 5% or more. Within raises and within cuts, the moved
-- campaigns alternate between move_now and hold in the order of xxhash64(plan_id, campaign_id), so nobody picks the
-- halves. With holdout 0 every moved campaign is move_now. src/loop/15_accept.sql stores its rows.
create or replace function plan_stage(plan_id STRING, extra_pct DOUBLE, holdout DOUBLE)
returns table (
  campaign_id STRING, channel STRING, direction STRING, arm STRING, spend_before DOUBLE, planned_spend_after DOUBLE,
  target_scale DOUBLE, spend_per_day0 DOUBLE, booked0 DOUBLE, value0 DOUBLE, platform0 DOUBLE,
  predicted_b03 DOUBLE, predicted_b05 DOUBLE, predicted_b07 DOUBLE
)
comment 'The plan a person accepts in step 6 of the Start here notebook: each campaign with its direction, its arm (move_now, hold, unchanged) and its baseline. holdout is 0.5 (stage half as a test) or 0.'
return
with pl as (select * from plan_budget(0, 0.5, 1.5, 0.5, cast(null as string), extra_pct)),
e as (select campaign_id, booked_conversions, booked_value, platform_conversions from campaign_economics),
b as (select datediff(max(rs.mature_through), min(d.date)) + 1 as days from campaign_daily d cross join run_settings rs where d.mature and d.spend > 0),
x as (
  select pl.*, pl.spend_after / pl.spend_before as scale,
         case when pl.spend_after / pl.spend_before >= 1.05 then 'raise' when pl.spend_after / pl.spend_before <= 0.95 then 'cut' else 'none' end as direction
  from pl
),
y as (
  select x.*, row_number() over (partition by direction order by xxhash64(plan_stage.plan_id, campaign_id), campaign_id) as k,
         case when holdout not in (0, 0.5) then raise_error('holdout must be 0 or 0.5') end as holdout_ok
  from x
),
z as (
  select y.*, case when y.direction = 'none' then 'unchanged' when holdout = 0 or y.k % 2 = 0 then 'move_now' else 'hold' end as arm
  from y where y.holdout_ok is null
)
select z.campaign_id, z.channel, z.direction, z.arm, z.spend_before, z.spend_after,
       case when z.arm = 'move_now' then z.scale else 1D end, z.spend_before / b.days,
       e.booked_conversions, e.booked_value, e.platform_conversions,
       e.booked_conversions * pow(case when z.arm = 'move_now' then z.scale else 1D end, 0.3),
       e.booked_conversions * pow(case when z.arm = 'move_now' then z.scale else 1D end, 0.5),
       e.booked_conversions * pow(case when z.arm = 'move_now' then z.scale else 1D end, 0.7)
from z join e using (campaign_id) cross join b;

create or replace view plan_to_execute
comment 'The newest accepted plan: each campaign with its current and new daily spend and its arm. Apply new_spend_per_day to move_now campaigns; keep hold and unchanged campaigns at their current spend.'
as
select l.campaign_id, l.channel, l.arm, l.direction,
       round(l.spend_per_day0, 2) as current_spend_per_day,
       round(l.spend_per_day0 * l.target_scale, 2) as new_spend_per_day,
       round(l.target_scale, 4) as scale, p.effective_from, p.plan_id
from plan_ledger_lines l
join (select * from plan_ledger where status = 'accepted' order by accepted_at desc limit 1) p using (plan_id)
order by l.arm, l.campaign_id;

-- The estimator of docs/value-loop.md, on rows of one or more groups (plan_id, read_type). valid = the row enters the
-- estimate. For holdout reads z = ln(target scale) for move_now and 0 for hold; direction is raise or cut. For the
-- observational read z = ds and direction is the channel. Δs, Δy and z are demeaned within each direction with weight w.
-- b = Σw·z·Δy / Σw·z·Δs; compliance = Σw·z·Δs / Σw·z²; σ² = max(1, Σw·e² / (n − 3)); se = sqrt(σ²·Σw·z²) / |Σw·z·Δs|.
-- The status rules run before the estimate is used. Predicted and measured change sum over valid move_now rows.
create or replace function readout_estimate(
  rows ARRAY<STRUCT<plan_id: STRING, read_type: STRING, direction: STRING, arm: STRING, valid: BOOLEAN, n0: DOUBLE, n1: DOUBLE,
                    ds: DOUBLE, dy: DOUBLE, z: DOUBLE, base: DOUBLE, value_per_conversion: DOUBLE, waiting: BOOLEAN>>
    COMMENT 'One struct per campaign row of a read.'
)
returns table (
  plan_id STRING, read_type STRING, status STRING, n_rows INT, n_move_now INT, n_hold INT, compliance DOUBLE,
  b DOUBLE, se DOUBLE, t DOUBLE, b_low DOUBLE, b_high DOUBLE, verdict STRING,
  predicted_change DOUBLE, predicted_low DOUBLE, predicted_high DOUBLE,
  measured_change DOUBLE, measured_low DOUBLE, measured_high DOUBLE, plain_difference DOUBLE,
  measured_value_change DOUBLE
)
comment 'The value-loop estimator on given rows. plan_readout calls it on plan_readout_lines; tests call it on hand-made rows.'
return
with r as (select q.* from (select explode(rows) as q)),
grp as (
  select plan_id, read_type, bool_or(waiting) as waiting,
         count_if(valid) as n, count_if(valid and arm = 'move_now') as n_move, count_if(valid and arm = 'hold') as n_hold
  from r group by plan_id, read_type
),
-- A half is empty in a direction: the direction has valid rows in one arm only (holdout reads).
halves as (
  select plan_id, read_type, count_if(nm = 0 or nh = 0) as n_empty
  from (select plan_id, read_type, direction, count_if(arm = 'move_now') as nm, count_if(arm = 'hold') as nh
        from r where valid group by all)
  group by all
),
v as (select r.*, 1 / (1 / n0 + 1 / n1) as w from r where valid),
m as (
  select plan_id, read_type, direction, sum(w * ds) / sum(w) as mds, sum(w * dy) / sum(w) as mdy, sum(w * z) / sum(w) as mz
  from v group by all
),
d as (
  select v.*, v.ds - m.mds as dst, v.dy - m.mdy as dyt, v.z - m.mz as zt
  from v join m using (plan_id, read_type, direction)
),
s as (
  select plan_id, read_type, count(distinct direction) as n_dir,
         sum(w * zt * dyt) as szy, sum(w * zt * dst) as szs, sum(w * zt * zt) as szz
  from d group by all
),
e as (
  select d.plan_id, d.read_type, sum(d.w * pow(d.dyt - s.szy / s.szs * d.dst, 2)) as see
  from d join s using (plan_id, read_type)
  where s.szs <> 0
  group by all
),
est as (
  select g.*, coalesce(h.n_empty, 0) as n_empty, s.szs, s.szz,
         s.szy / nullif(s.szs, 0) as b,
         case when g.read_type <> 'observational' then s.szs / nullif(s.szz, 0) end as compliance,
         sqrt(greatest(1, e.see / nullif(g.n - case when g.read_type = 'observational' then s.n_dir + 1 else 3 end, 0)) * s.szz) / nullif(abs(s.szs), 0) as se,
         case when g.n - case when g.read_type = 'observational' then s.n_dir + 1 else 3 end between 1 and 30
              then element_at(array(12.706D, 4.303D, 3.182D, 2.776D, 2.571D, 2.447D, 2.365D, 2.306D, 2.262D, 2.228D, 2.201D, 2.179D,
                                    2.160D, 2.145D, 2.131D, 2.120D, 2.110D, 2.101D, 2.093D, 2.086D, 2.080D, 2.074D, 2.069D, 2.064D,
                                    2.060D, 2.056D, 2.052D, 2.048D, 2.045D, 2.042D),
                              cast(g.n - case when g.read_type = 'observational' then s.n_dir + 1 else 3 end as int))
              else 1.96D end as t
  from grp g
  left join halves h using (plan_id, read_type)
  left join s using (plan_id, read_type)
  left join e using (plan_id, read_type)
),
st as (
  select est.*,
         case when waiting then 'waiting'
              when compliance is not null and compliance < 0.5 then 'not_executed'
              when n < 8 or (read_type <> 'observational' and n_empty > 0) or b is null then 'not_enough_data'
              when read_type <> 'observational' and t * se > 0.25 then 'not_enough_power'
              else 'read' end as status
  from est
),
chg as (
  select plan_id, read_type,
         sum(base * (exp(0.5 * ds) - 1)) as pred, sum(base * (exp(0.3 * ds) - 1)) as pred_lo, sum(base * (exp(0.7 * ds) - 1)) as pred_hi,
         sum(n1 - base) as plain
  from v where arm = 'move_now' group by all
)
select st.plan_id, st.read_type, st.status, cast(st.n as int), cast(st.n_move as int), cast(st.n_hold as int),
       case when st.status <> 'waiting' then st.compliance end,
       case when st.status not in ('waiting', 'not_enough_data') then st.b end,
       case when st.status not in ('waiting', 'not_enough_data') then st.se end,
       case when st.status not in ('waiting', 'not_enough_data') then st.t end,
       case when st.status not in ('waiting', 'not_enough_data') then st.b - st.t * st.se end,
       case when st.status not in ('waiting', 'not_enough_data') then st.b + st.t * st.se end,
       case when st.status = 'read' and st.read_type <> 'observational' then
            case when st.b + st.t * st.se < 0.3 then 'below_range' when st.b - st.t * st.se > 0.7 then 'above_range' else 'within_range' end end,
       chg.pred, chg.pred_lo, chg.pred_hi,
       case when st.status not in ('waiting', 'not_enough_data') then mc.meas end,
       case when st.status not in ('waiting', 'not_enough_data') then mc.meas_lo end,
       case when st.status not in ('waiting', 'not_enough_data') then mc.meas_hi end,
       case when st.status <> 'waiting' then chg.plain end,
       case when st.status not in ('waiting', 'not_enough_data') then mc.meas_value end
from st
left join chg using (plan_id, read_type)
left join (
  select v.plan_id, v.read_type,
         sum(v.base * (exp(st2.b * v.ds) - 1)) as meas,
         sum(v.base * (exp((st2.b - st2.t * st2.se) * v.ds) - 1)) as meas_lo,
         sum(v.base * (exp((st2.b + st2.t * st2.se) * v.ds) - 1)) as meas_hi,
         sum(v.base * (exp(st2.b * v.ds) - 1) * coalesce(v.value_per_conversion, 0)) as meas_value
  from v join st st2 using (plan_id, read_type)
  where v.arm = 'move_now'
  group by all
) mc using (plan_id, read_type);

create or replace view plan_readout_lines
comment 'Per accepted plan, read type (booked, early_platform, observational) and campaign: arm, target and executed scale, the counts before (n0, in B) and after (n1, in E), base (the count expected without the move) and the plain difference n1 - base. small_sample = the row is left out of the estimate (n0 < 30 or n1 < 5).'
as
with p as (
  select p.*, date_add(p.effective_from, p.eval_days - 1) as eval_end from plan_ledger p where p.status = 'accepted'
),
rs as (select as_of_date, mature_through from run_settings),
e as (
  select l.plan_id, l.campaign_id, sum(d.spend) as spend1, sum(d.booked_conversions) as booked1, sum(d.platform_conversions) as platform1
  from plan_ledger_lines l
  join p using (plan_id)
  join campaign_daily d on d.campaign_id = l.campaign_id and d.date between p.effective_from and p.eval_end
  group by all
),
t as (select explode(array('booked', 'early_platform', 'observational')) as read_type),
x as (
  select l.plan_id, t.read_type, l.campaign_id, l.channel, l.direction, l.arm, l.target_scale,
         p.baseline_days, p.eval_days, p.eval_end, p.holdout_share,
         l.spend_per_day0 as s0, coalesce(e.spend1, 0) / p.eval_days as s1,
         case when t.read_type = 'early_platform' then l.platform0 else l.booked0 end as n0,
         coalesce(case when t.read_type = 'early_platform' then e.platform1 else e.booked1 end, 0) as n1,
         l.value0 / nullif(l.booked0, 0) as value_per_conversion,
         case when t.read_type = 'early_platform' then p.eval_end > rs.as_of_date
              else p.eval_end > rs.as_of_date or p.eval_end > rs.mature_through end as waiting
  from plan_ledger_lines l
  join p using (plan_id)
  cross join t
  cross join rs
  left join e using (plan_id, campaign_id)
  -- Holdout plans get the booked and the early read; plans with no holdout get the observational read only.
  where (p.holdout_share > 0 and t.read_type <> 'observational') or (p.holdout_share = 0 and t.read_type = 'observational' and l.arm = 'move_now')
),
y as (
  select x.*,
         case when read_type = 'observational' then channel else direction end as grp,
         x.arm in ('move_now', 'hold') and x.n0 >= 30 and x.n1 >= 5 and x.s1 > 0 and x.s0 > 0 as valid
  from x
),
g as (
  -- Growth per direction from the valid hold rows: (Σ n1 / days_E) / (Σ n0 / days_B). 1 for the observational read.
  select plan_id, read_type, direction,
         (sum(n1) / max(eval_days)) / nullif(sum(n0) / max(baseline_days), 0) as growth
  from y where valid and arm = 'hold' group by all
)
select y.plan_id, y.read_type, y.campaign_id, y.channel, y.direction, y.arm, y.grp,
       y.target_scale, y.s1 / nullif(y.s0, 0) as executed_scale, y.s0, y.s1, y.n0, y.n1,
       y.n0 / y.baseline_days * case when y.read_type = 'observational' then 1 else g.growth end * y.eval_days as base,
       y.n1 - y.n0 / y.baseline_days * case when y.read_type = 'observational' then 1 else g.growth end * y.eval_days as plain_difference,
       not y.valid as small_sample, y.valid, y.waiting, y.value_per_conversion,
       case when y.valid then ln(y.s1 / y.s0) end as ds,
       case when y.valid then ln((y.n1 / y.eval_days) / (y.n0 / y.baseline_days)) end as dy,
       case when y.read_type = 'observational' then case when y.valid then ln(y.s1 / y.s0) end
            when y.arm = 'move_now' then ln(y.target_scale) else 0D end as z
from y
left join g using (plan_id, read_type, direction);

create or replace view plan_readout
comment 'One row per accepted plan and read type: status, days until readable, counts per half, compliance, the measured exponent b with its interval, predicted and measured change in booked conversions with ranges, the verdict and claim_scope. Read status first: only status read has a verdict.'
as
with p as (select * from plan_ledger where status = 'accepted'),
rs as (select as_of_date from run_settings),
est as (
  select * from readout_estimate((
    select collect_list(named_struct('plan_id', plan_id, 'read_type', read_type, 'direction', grp, 'arm', arm, 'valid', valid,
                                     'n0', n0, 'n1', n1, 'ds', ds, 'dy', dy, 'z', z, 'base', base,
                                     'value_per_conversion', value_per_conversion, 'waiting', waiting))
    from plan_readout_lines))
)
select p.plan_id, p.accepted_at, p.accepted_by, p.decided_by, p.extra_pct, p.extra_budget, p.holdout_share,
       p.effective_from, p.eval_days, p.read_after, est.read_type, est.status,
       greatest(datediff(case when est.read_type = 'early_platform' then date_add(p.effective_from, p.eval_days - 1) else p.read_after end, rs.as_of_date), 0) as days_until_readable,
       est.n_rows, est.n_move_now, est.n_hold, est.compliance, 0.5D as assumed_b, est.b, est.se, est.b_low, est.b_high, est.verdict,
       est.predicted_change, est.predicted_low, est.predicted_high, est.measured_change, est.measured_low, est.measured_high,
       est.plain_difference, est.measured_value_change,
       case est.status
         when 'waiting' then concat('Readable on ', cast(case when est.read_type = 'early_platform' then date_add(p.effective_from, p.eval_days - 1) else p.read_after end as string), '.')
         when 'not_executed' then 'Less than half of the planned change was made. Nothing to read.'
         when 'not_enough_data' then 'Too few campaigns to compare.'
         when 'not_enough_power' then 'The test cannot tell a weak response from a strong one. This is not ''no effect''.'
         else concat(case est.read_type when 'early_platform' then 'Early signal on the platform count. Decide on the booked outcome. '
                                        when 'observational' then 'Observational. The plan chose these campaigns, so this is not a test. Campaigns that looked good tend to fall back. '
                                        else '' end,
                     'Measured b = ', format_number(est.b, 2), ' (range ', format_number(est.b_low, 2), ' to ', format_number(est.b_high, 2),
                     '). The plan assumed 0.5.',
                     case est.verdict when 'below_range' then ' The response was weaker than the plan assumed.'
                                      when 'above_range' then ' The response was stronger than the plan assumed.'
                                      when 'within_range' then ' The response was in the range the plan assumed.' else '' end,
                     case when est.read_type = 'booked' then ' Value is shown as conversions times the baseline value per conversion.' else '' end)
       end as text,
       'Booked outcomes are your own attribution. This shows how they responded to the spend change. It does not show incrementality.' as claim_scope
from est
join p using (plan_id)
cross join rs;

create or replace view response_evidence
comment 'The response exponent measured so far: the read results of type booked of every accepted plan, pooled with weight 1/se^2. Empty until the first read.'
as
select 'all' as scope, count(*) as n_reads, sum(b / (se * se)) / sum(1 / (se * se)) as b, 1 / sqrt(sum(1 / (se * se))) as se,
       sum(b / (se * se)) / sum(1 / (se * se)) - 1.96 / sqrt(sum(1 / (se * se))) as b_low,
       sum(b / (se * se)) / sum(1 / (se * se)) + 1.96 / sqrt(sum(1 / (se * se))) as b_high,
       0.5D as assumed_b,
       'Booked outcomes are your own attribution. This shows how they responded to spend changes. It does not show incrementality.' as claim_scope
from plan_readout
where read_type = 'booked' and status = 'read'
having count(*) > 0;
