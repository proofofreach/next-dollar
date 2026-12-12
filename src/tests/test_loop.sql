-- Value-loop readout tests (docs/value-loop.md), run on every dataset by the verify job. Each statement returns one row
-- and raises an error on failure. LP1 to LP3 feed the estimator readout_estimate hand-made rows; the expected numbers
-- were computed by hand with the formulas of docs/value-loop.md (weights w = 1 / (1/n0 + 1/n1), demeaned within direction).
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- Five hand-made plans: A (12 campaigns, full compliance), B (compliance 0.30), C (6 campaigns, one direction),
-- D (A, but the evaluation window is not mature), E (A's design at low volume).
create or replace temporary view loop_case_rows as
select plan_id, read_type, direction, arm, true as valid, n0, n1, ds, dy, z, 100D as base, 1000D as value_per_conversion, waiting
from values
  ('A', 'booked', 'raise', 'move_now', 4000.0D, 1500.0D, 0.333D, 0.1595D, ln(1.4D), false),
  ('A', 'booked', 'raise', 'hold', 4010.0D, 1505.0D, 0.003D, -0.0071D, 0D, false),
  ('A', 'booked', 'raise', 'move_now', 4020.0D, 1510.0D, 0.3372D, 0.1659D, ln(1.4D), false),
  ('A', 'booked', 'raise', 'hold', 4030.0D, 1515.0D, -0.0088D, -0.0043D, 0D, false),
  ('A', 'booked', 'raise', 'move_now', 4040.0D, 1520.0D, 0.3272D, 0.1623D, ln(1.4D), false),
  ('A', 'booked', 'raise', 'hold', 4050.0D, 1525.0D, -0.0086D, -0.0125D, 0D, false),
  ('A', 'booked', 'cut', 'move_now', 4060.0D, 1530.0D, -0.5123D, -0.2496D, ln(0.6D), false),
  ('A', 'booked', 'cut', 'hold', 4070.0D, 1535.0D, -0.0075D, -0.0093D, 0D, false),
  ('A', 'booked', 'cut', 'move_now', 4080.0D, 1540.0D, -0.5083D, -0.2452D, ln(0.6D), false),
  ('A', 'booked', 'cut', 'hold', 4090.0D, 1545.0D, 0.0015D, -0.0013D, 0D, false),
  ('A', 'booked', 'cut', 'move_now', 4100.0D, 1550.0D, -0.5013D, -0.2597D, ln(0.6D), false),
  ('A', 'booked', 'cut', 'hold', 4110.0D, 1555.0D, 0.0072D, -0.0006D, 0D, false),
  ('B', 'booked', 'raise', 'move_now', 4000.0D, 1500.0D, 0.0938D, 0.0393D, ln(1.4D), false),
  ('B', 'booked', 'raise', 'hold', 4010.0D, 1505.0D, -0.0038D, 0.0044D, 0D, false),
  ('B', 'booked', 'raise', 'move_now', 4020.0D, 1510.0D, 0.0945D, 0.0489D, ln(1.4D), false),
  ('B', 'booked', 'raise', 'hold', 4030.0D, 1515.0D, 0.0028D, -0.0012D, 0D, false),
  ('B', 'booked', 'raise', 'move_now', 4040.0D, 1520.0D, 0.1019D, 0.0422D, ln(1.4D), false),
  ('B', 'booked', 'raise', 'hold', 4050.0D, 1525.0D, -0.0088D, -0.0103D, 0D, false),
  ('B', 'booked', 'cut', 'move_now', 4060.0D, 1530.0D, -0.1496D, -0.0763D, ln(0.6D), false),
  ('B', 'booked', 'cut', 'hold', 4070.0D, 1535.0D, -0.0037D, -0.0001D, 0D, false),
  ('B', 'booked', 'cut', 'move_now', 4080.0D, 1540.0D, -0.1541D, -0.0811D, ln(0.6D), false),
  ('B', 'booked', 'cut', 'hold', 4090.0D, 1545.0D, 0.0059D, 0.0069D, 0D, false),
  ('B', 'booked', 'cut', 'move_now', 4100.0D, 1550.0D, -0.1583D, -0.0777D, ln(0.6D), false),
  ('B', 'booked', 'cut', 'hold', 4110.0D, 1555.0D, 0.0005D, 0.0078D, 0D, false),
  ('C', 'booked', 'raise', 'move_now', 4000.0D, 1500.0D, 0.333D, 0.1595D, ln(1.4D), false),
  ('C', 'booked', 'raise', 'hold', 4010.0D, 1505.0D, 0.003D, -0.0071D, 0D, false),
  ('C', 'booked', 'raise', 'move_now', 4020.0D, 1510.0D, 0.3372D, 0.1659D, ln(1.4D), false),
  ('C', 'booked', 'raise', 'hold', 4030.0D, 1515.0D, -0.0088D, -0.0043D, 0D, false),
  ('C', 'booked', 'raise', 'move_now', 4040.0D, 1520.0D, 0.3272D, 0.1623D, ln(1.4D), false),
  ('C', 'booked', 'raise', 'hold', 4050.0D, 1525.0D, -0.0086D, -0.0125D, 0D, false),
  ('D', 'booked', 'raise', 'move_now', 4000.0D, 1500.0D, 0.333D, 0.1595D, ln(1.4D), true),
  ('D', 'booked', 'raise', 'hold', 4010.0D, 1505.0D, 0.003D, -0.0071D, 0D, true),
  ('D', 'booked', 'raise', 'move_now', 4020.0D, 1510.0D, 0.3372D, 0.1659D, ln(1.4D), true),
  ('D', 'booked', 'raise', 'hold', 4030.0D, 1515.0D, -0.0088D, -0.0043D, 0D, true),
  ('D', 'booked', 'raise', 'move_now', 4040.0D, 1520.0D, 0.3272D, 0.1623D, ln(1.4D), true),
  ('D', 'booked', 'raise', 'hold', 4050.0D, 1525.0D, -0.0086D, -0.0125D, 0D, true),
  ('D', 'booked', 'cut', 'move_now', 4060.0D, 1530.0D, -0.5123D, -0.2496D, ln(0.6D), true),
  ('D', 'booked', 'cut', 'hold', 4070.0D, 1535.0D, -0.0075D, -0.0093D, 0D, true),
  ('D', 'booked', 'cut', 'move_now', 4080.0D, 1540.0D, -0.5083D, -0.2452D, ln(0.6D), true),
  ('D', 'booked', 'cut', 'hold', 4090.0D, 1545.0D, 0.0015D, -0.0013D, 0D, true),
  ('D', 'booked', 'cut', 'move_now', 4100.0D, 1550.0D, -0.5013D, -0.2597D, ln(0.6D), true),
  ('D', 'booked', 'cut', 'hold', 4110.0D, 1555.0D, 0.0072D, -0.0006D, 0D, true),
  ('E', 'booked', 'raise', 'move_now', 40.0D, 15.0D, 0.3594D, 0.1585D, ln(1.4D), false),
  ('E', 'booked', 'raise', 'hold', 50.0D, 20.0D, 0.048D, -0.0142D, 0D, false),
  ('E', 'booked', 'raise', 'move_now', 60.0D, 25.0D, 0.3283D, 0.1899D, ln(1.4D), false),
  ('E', 'booked', 'raise', 'hold', 70.0D, 30.0D, -0.0348D, -0.0185D, 0D, false),
  ('E', 'booked', 'raise', 'move_now', 80.0D, 35.0D, 0.2904D, 0.162D, ln(1.4D), false),
  ('E', 'booked', 'raise', 'hold', 90.0D, 40.0D, 0.0265D, 0.0206D, 0D, false),
  ('E', 'booked', 'cut', 'move_now', 100.0D, 45.0D, -0.4733D, -0.2553D, ln(0.6D), false),
  ('E', 'booked', 'cut', 'hold', 110.0D, 50.0D, 0.0195D, 0.0192D, 0D, false),
  ('E', 'booked', 'cut', 'move_now', 120.0D, 55.0D, -0.5028D, -0.2558D, ln(0.6D), false),
  ('E', 'booked', 'cut', 'hold', 130.0D, 60.0D, 0.034D, 0.0615D, 0D, false),
  ('E', 'booked', 'cut', 'move_now', 140.0D, 65.0D, -0.5134D, -0.2403D, ln(0.6D), false),
  ('E', 'booked', 'cut', 'hold', 150.0D, 70.0D, -0.0439D, -0.0018D, 0D, false)
as t(plan_id, read_type, direction, arm, n0, n1, ds, dy, z, waiting);

create or replace temporary view loop_case as
select * from readout_estimate((select collect_list(named_struct('plan_id', plan_id, 'read_type', read_type, 'direction', direction, 'arm', arm,
  'valid', valid, 'n0', n0, 'n1', n1, 'ds', ds, 'dy', dy, 'z', z, 'base', base, 'value_per_conversion', value_per_conversion, 'waiting', waiting)) from loop_case_rows));

-- LP1. Plan A: b, se and compliance equal the hand computation within 1e-9; t = 2.262 (9 degrees of freedom); read, within_range.
select case when abs(b - 0.49336863281745236) > 1e-9 or abs(se - 0.04014433178377689) > 1e-9 or abs(compliance - 0.9964350910582694) > 1e-9
              or abs(t - 2.262) > 1e-12 or status <> 'read' or verdict <> 'within_range'
            then raise_error(concat('LP1 plan A: b ', b, ' se ', se, ' compliance ', compliance, ' t ', t, ' ', status, ' ', coalesce(verdict, 'no verdict')))
            else concat('LP1 pass: b ', round(b, 6), ', se ', round(se, 6), ', compliance ', round(compliance, 6), ', read, within_range') end as lp1
from loop_case where plan_id = 'A';

-- LP2. Each status rule: B not_executed (compliance 0.30), C not_enough_data (6 rows), D waiting, E not_enough_power.
select case when concat_ws(' ', array_sort(collect_list(concat(plan_id, '=', status)))) <> 'A=read B=not_executed C=not_enough_data D=waiting E=not_enough_power'
            then raise_error(concat('LP2 statuses: ', concat_ws(' ', array_sort(collect_list(concat(plan_id, '=', status))))))
            else 'LP2 pass: read, not_executed, not_enough_data, waiting, not_enough_power' end as lp2
from loop_case;

-- LP3. Only status read has a verdict; waiting rows show no estimate.
select case when count_if(status <> 'read' and verdict is not null) > 0 or count_if(status = 'waiting' and b is not null) > 0
            then raise_error('LP3 a row that is not read has a verdict, or a waiting row has an estimate')
            else concat('LP3 pass: ', count(*), ' reads; verdicts only on status read') end as lp3
from loop_case;

-- LP4. The live views run, and their text and claim_scope pass the wording rule.
select case when count_if(text rlike '(?i)\\b(real|true|proved?|proven|incremental)\\b' or claim_scope rlike '(?i)\\b(real|true|proved?|proven)\\b') > 0
            then raise_error('LP4 plan_readout text breaks the wording rule')
            when count_if(status <> 'read' and verdict is not null) > 0 then raise_error('LP4 a plan_readout row that is not read has a verdict')
            else concat('LP4 pass: plan_readout ', count(*), ' rows; plan_readout_lines ', (select count(*) from plan_readout_lines),
                        ' rows; response_evidence ', (select count(*) from response_evidence), ' rows; wording rule holds') end as lp4
from plan_readout;
