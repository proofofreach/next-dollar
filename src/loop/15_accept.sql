-- Accept a plan: insert one row into plan_ledger and one row per campaign into plan_ledger_lines. Run by step 6 of the
-- Company setup notebook (and by scripts/test_loop.sh). It reads the current build: plan_budget and run_settings.
-- Parameters: plan_id (a new UUID from the caller), plan_extra_pct (0 = rebalance), plan_holdout (0.5 = stage half as a
-- test, 0 = no holdout), plan_effective_from (empty = the day after as_of_date), decided_by, plan_note, eval_days.
-- The lines come from plan_stage (src/loop/14_stage.sql, run first), the same function the notebook shows before you accept.
-- Running it again with the same plan_id adds nothing.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

insert into plan_ledger_lines
select {{plan_id}}, s.*
from plan_stage({{plan_id}}, cast({{plan_extra_pct}} as double), cast({{plan_holdout}} as double)) s
where case when {{plan_id}} rlike '^[0-9a-f-]{36}$' then true else raise_error('plan_id must be a UUID') end
  and not exists (select 1 from plan_ledger_lines where plan_id = {{plan_id}});

insert into plan_ledger
with rs as (select * from run_settings),
b as (select min(d.date) as start_date from campaign_daily d where d.mature and d.spend > 0),
l as (select sum(booked0) as n0, sum(predicted_b03) as p3, sum(predicted_b05) as p5, sum(predicted_b07) as p7 from plan_ledger_lines where plan_id = {{plan_id}}),
f as (select coalesce(try_cast(nullif({{plan_effective_from}}, '') as date), date_add(rs.as_of_date, 1)) as eff, cast({{eval_days}} as int) as ed from rs)
select {{plan_id}}, current_timestamp(), current_user(), nullif({{decided_by}}, ''), nullif({{plan_note}}, ''), 'accepted', null, null,
       0D, cast({{plan_extra_pct}} as double), 0.5D, 1.5D, 0.5D, rs.primary_outcome, cast({{plan_holdout}} as double),
       rs.as_of_date, b.start_date, rs.mature_through, datediff(rs.mature_through, b.start_date) + 1, rs.maturity_days,
       f.eff, f.ed, date_add(f.eff, f.ed - 1 + rs.maturity_days),
       l.p3 - l.n0, l.p5 - l.n0, l.p7 - l.n0
from rs cross join b cross join l cross join f
where l.n0 is not null and not exists (select 1 from plan_ledger where plan_id = {{plan_id}});

select concat('plan ', p.plan_id, ' accepted by ', p.accepted_by, ': ', count_if(l.arm = 'move_now'), ' campaigns move now, ', count_if(l.arm = 'hold'),
              ' held, ', count_if(l.arm = 'unchanged'), ' unchanged; readable on ', cast(max(p.read_after) as string)) as accepted
from plan_ledger p join plan_ledger_lines l using (plan_id)
where p.plan_id = {{plan_id}}
group by p.plan_id, p.accepted_by;
