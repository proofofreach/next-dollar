-- Smoke test, demo only: the truth-scoring table the dashboard and the Genie agent read is complete.
-- 4 worlds x (rebalance: today, 5 plans, oracle = 7; next_10pct: today, pro_rata, 5 plans, oracle = 8) = 60 rows.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when count(*) <> 60 then raise_error(concat('SM9 truth_scores has ', count(*), ' rows, expected 60'))
            when count_if(share_of_attainable_gain is null) > 0 then raise_error('SM9 truth_scores has NULL shares')
            else concat('SM9 pass: truth_scores ', count(*), ' rows') end as smoke_truth
from truth_scores;
