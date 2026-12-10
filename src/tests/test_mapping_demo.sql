-- Campaign map test, demo only (it reads the planted links in sample_mapping_truth), run by the verify job.
-- It returns one row and raises an error on failure. The pass message includes the measured value.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- MP5. Demo only: the seed equals the planted mismatches; the queue equals the CRM-only campaigns; 64 IDs resolve exact.
select case when s.n_seed <> 16 or s.n_seed_wrong > 0
              then raise_error(concat('MP5 demo_seed rows ', s.n_seed, ', of which ', s.n_seed_wrong, ' differ from sample_mapping_truth'))
            when q.n <> 4 or q.n_wrong > 0
              then raise_error(concat('MP5 booked_no_spend queue has ', q.n, ' rows, ', q.n_wrong, ' not crm_only'))
            when e.n_exact <> 64 then raise_error(concat('MP5 ', e.n_exact, ' IDs resolve exact, expected 64'))
            else concat('MP5 pass: 16 seeded links match the planted truth; queue = 4 crm_only campaigns; 64 exact; booked in the queue ',
                        format_number(q.conv, 1), ' opportunities, ', format_number(q.val, 0), ' value') end as mp5_demo
from (select count(*) n_seed,
             count_if(t.source_campaign_id is null or t.source_campaign_id <> m.source_campaign_id or t.kind <> 'mismatched') n_seed_wrong
      from campaign_map m left join sample_mapping_truth t using (crm_campaign_id)
      where m.approved_by = 'demo_seed') s
cross join (select count(*) n, count_if(t.kind is distinct from 'crm_only') n_wrong, sum(u.booked_conversions) conv, sum(u.booked_value) val
            from unmatched_campaigns u left join sample_mapping_truth t on t.crm_campaign_id = u.campaign_id
            where u.side = 'booked_no_spend') q
cross join (select count_if(map_method = 'exact') n_exact from campaign_map_effective) e;
