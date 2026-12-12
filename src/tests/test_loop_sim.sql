-- Value-loop simulation thresholds S1 and S2 and the quoted simulation numbers (docs/value-loop.md), demo only, run by the verify job when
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

-- SC1. Claims: every simulation number that docs/value-loop.md quotes, against the tables (rounded as quoted).
select case when not (
         (select round(100 * false_positive_rate, 1) from sim_reader_summary where world = 'flat' and volume = 'demo') = 4.8
     and (select round(100 * false_positive_rate, 1) from sim_reader_summary where world = 'flat' and volume = 'one_tenth') = 3.3
     and (select round(100 * min(coverage_b_star), 1) from sim_reader_summary where volume = 'demo') = 95.1
     and (select round(100 * max(coverage_b_star), 1) from sim_reader_summary where volume = 'demo') = 96.1
     and (select round(100 * share_at_or_above_hold, 0) from sim_loop_summary where world = 'hill_saturated_winners' and volume = 'demo' and arm = 'loop') = 0
     and (select round(100 * median_gain_vs_hold, 2) from sim_loop_summary where world = 'hill_saturated_winners' and volume = 'demo' and arm = 'loop') = -1.28
     and (select round(100 * median_gain_vs_hold, 2) from sim_loop_summary where world = 'hill_saturated_winners' and volume = 'demo' and arm = 'shipped') = -1.77
     and (select concat_ws(' ', array_sort(collect_list(concat(world, '=', cast(round(100 * l.median_gain_vs_hold / s.median_gain_vs_hold, 0) as int)))))
          from (select world, median_gain_vs_hold from sim_loop_summary where volume = 'demo' and arm = 'loop') l
          join (select world, median_gain_vs_hold from sim_loop_summary where volume = 'demo' and arm = 'shipped') s using (world)
          where world in ('power_b05', 'power_mixed_b', 'hill_random')) = 'hill_random=74 power_b05=74 power_mixed_b=76'
     and (select round(100 * median_gain_vs_hold, 2) from sim_loop_summary where world = 'hill_saturated_winners' and volume = 'one_tenth' and arm = 'loop') = -2.07
     and (select round(100 * min(share_not_enough_data), 0) from sim_reader_summary where volume = 'one_tenth') >= 95
     and (select max(share_read) from sim_reader_summary where volume = 'one_tenth') = 0
     and (select concat(cast(round(100 * min(share_read), 0) as int), '-', cast(round(100 * max(share_read), 0) as int), ' ', cast(round(100 * min(share_not_enough_power), 0) as int), '-',
                        cast(round(100 * max(share_not_enough_power), 0) as int), ' ', round(min(median_half_width), 2), '-', round(max(median_half_width), 2))
          from sim_reader_summary where volume = 'demo') = '22-27 73-78 0.33-0.39'
     and (select round(sum(booked_conversions) / count(*) / max(r.period_days) * 28, 0) from campaign_economics cross join run_settings r where reliable) = 35
     and (select round(max(plan_b), 3) || ' ' || round(max(plan_se), 3) from sim_tie_readout) = '0.553 0.106')
            then raise_error('SC1 a simulation number in docs/value-loop.md differs from sim_reader_summary, sim_loop_summary or sim_tie_readout')
            else 'SC1 pass: the simulation numbers in docs/value-loop.md match the tables' end as sc1;
