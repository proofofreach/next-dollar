-- Value-loop simulation thresholds S1 and S2 (docs/value-loop.md), demo only, run by the verify job when
-- sim_reader_summary exists (the job next_dollar_simulate writes it). The thresholds were fixed before the first run.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- S1. In the flat world (no response), the interval leaves out 0 in at most 8% of tests (demo volume).
select case when false_positive_rate > 0.08 then raise_error(concat('S1 false-positive rate ', false_positive_rate, ' > 0.08'))
            else concat('S1 pass: flat world, interval leaves out 0 in ', format_number(100 * false_positive_rate, 1), '% of ', n_with_interval,
                        ' tests', case when false_positive_rate < 0.02 then ' (conservative: under 2%)' else '' end) end as s1
from sim_reader_summary where world = 'flat' and volume = 'demo';

-- S2. The interval covers b* in at least 90% of tests, per world, at demo volume.
select case when count_if(coverage_b_star < 0.90) > 0
            then raise_error(concat('S2 coverage below 90%: ', concat_ws(', ', collect_list(concat(world, ' ', round(coverage_b_star, 3))) filter (where coverage_b_star < 0.90))))
            else concat('S2 pass: coverage of b* ', concat_ws(', ', collect_list(concat(world, ' ', format_number(100 * coverage_b_star, 1), '%')))) end as s2
from sim_reader_summary where volume = 'demo';
