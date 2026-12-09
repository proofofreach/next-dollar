-- Fit a response exponent b per campaign from day-to-day spend variation:
-- ln(platform conversions) = a + b * ln(spend). Platform conversions are used for the slope because they have more
-- signal per day; the booked view is assumed to scale with them within a campaign.
-- Caution: a naive fit is only valid when daily spend moves for reasons unrelated to demand (budget tests, pacing
-- caps). On real data spend rises on high-demand days, so b comes out too high. Treat fitted b as a check on the
-- assumed range, not as truth. The planner still takes b as an argument.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table response_curves
comment 'Per-campaign response exponent b fitted from daily data, with an approximate 95% interval. status = fitted when the fit is usable, otherwise why not. Use as a check on the assumed b, not as truth: spend that follows demand biases b upward.'
as
with d as (
  select campaign_id, ln(spend) as x, ln(platform_conversions) as y
  from campaign_daily
  where spend > 0 and platform_conversions > 0
),
f as (
  select campaign_id, count(*) as n_days,
         regr_slope(y, x) as b, regr_r2(y, x) as r2,
         stddev_samp(x) as sx, stddev_samp(y) as sy,
         exp(avg(x)) as typical_daily_spend
  from d group by campaign_id
),
e as (
  select f.*,
         case when n_days > 2 and sx > 0 then sqrt(greatest(1 - r2, 0) / (n_days - 2)) * sy / sx end as se
  from f
)
select e.campaign_id, e.n_days, round(e.b, 3) as b, round(e.se, 3) as se,
       round(e.b - 1.96 * e.se, 3) as b_low, round(e.b + 1.96 * e.se, 3) as b_high, round(e.r2, 3) as r2,
       round(e.sx, 3) as spend_variation,
       case when e.n_days < 28 then 'too few days'
            when e.sx < 0.1 then 'spend too stable to fit'
            when e.se > 0.1 then 'too noisy'
            when e.b <= 0 or e.b >= 1.2 then 'implausible slope'
            else 'fitted' end as status
from e
join campaign_economics c using (campaign_id)
where c.reliable;
