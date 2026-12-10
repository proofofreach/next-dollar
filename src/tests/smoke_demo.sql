-- Smoke test, demo only: the truth-scoring table the dashboard and the Genie agent read is complete (SM9), and the
-- seeded campaign map and the unmatched queue have the planted size (SM12).
-- 4 worlds x (rebalance: today, 5 plans, oracle = 7; next_10pct: today, pro_rata, 5 plans, oracle = 8) = 60 rows.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when t.n <> 60 then raise_error(concat('SM9 truth_scores has ', t.n, ' rows, expected 60'))
            when t.n_null > 0 then raise_error('SM9 truth_scores has NULL shares')
            when m.n_seed <> 16 or q.n <> 4
              then raise_error(concat('SM12 campaign_map has ', m.n_seed, ' demo_seed rows (expected 16); unmatched_campaigns has ', q.n,
                                      ' booked_no_spend rows (expected 4)'))
            else concat('SM9 pass: truth_scores ', t.n, ' rows; SM12 pass: 16 seeded links, 4 CRM campaigns in the queue') end as smoke_truth
from (select count(*) n, count_if(share_of_attainable_gain is null) n_null from truth_scores) t
cross join (select count_if(approved_by = 'demo_seed') n_seed from campaign_map) m
cross join (select count_if(side = 'booked_no_spend') n from unmatched_campaigns) q;
