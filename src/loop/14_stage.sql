-- The staged plan as a table function, plan_stage. Not part of the build: step 6 of the Company setup notebook and
-- scripts/test_loop.sh run this file before they show or accept a plan (the runner's stages stage and accept).
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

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
comment 'The plan a person accepts in step 6 of the Company setup notebook: each campaign with its direction, its arm (move_now, hold, unchanged) and its baseline. holdout is 0.5 (stage half as a test) or 0.'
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
