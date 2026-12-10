-- Campaign map tests, run on every dataset by the verify job. Each statement returns one row and raises an error on
-- failure. The pass message includes the measured value.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

-- MP1. Conservation: mapped + unmapped booked totals equal the input totals.
select case when abs(m.conv - i.conv) > 0.01 or abs(m.val - i.val) > 0.01
            then raise_error(concat('MP1 input_booked_mapped totals ', m.conv, ' / ', m.val, ' <> input ', i.conv, ' / ', i.val))
            else concat('MP1 pass: booked conversions ', format_number(i.conv, 2), ' (mapped ', format_number(m.conv_mapped, 2), ', unmapped ',
                        format_number(m.conv - m.conv_mapped, 2), '); value ', format_number(i.val, 2)) end as mp1_conservation
from (select coalesce(sum(conversions), 0) conv, coalesce(sum(value), 0) val,
             coalesce(sum(conversions) filter (where campaign_id is not null), 0) conv_mapped
      from input_booked_mapped) m
cross join (select coalesce(sum(conversions), 0) conv, coalesce(sum(value), 0) val from input_booked_conversions) i;

-- MP2. campaign_daily booked totals (all days) equal the mapped totals: the model reads booked outcomes through the map.
select case when abs(d.conv - m.conv) > 0.01 or abs(d.val - m.val) > 0.01
            then raise_error(concat('MP2 campaign_daily booked ', d.conv, ' / ', d.val, ' <> mapped ', m.conv, ' / ', m.val))
            else concat('MP2 pass: campaign_daily booked = mapped booked (', format_number(m.conv, 2), ' conversions, ', format_number(m.val, 2), ' value)') end as mp2_model_reads_map
from (select coalesce(sum(booked_conversions), 0) conv, coalesce(sum(booked_value), 0) val from campaign_daily) d
cross join (select coalesce(sum(conversions), 0) conv, coalesce(sum(value), 0) val from input_booked_mapped where campaign_id is not null) m;

-- MP3. Criteo only: every CRM ID resolves as exact, the booked_no_spend queue is empty, campaign_map is empty.
select case when {{dataset}} <> 'criteo' then 'MP3 skipped: criteo only'
            when e.n_other > 0 or q.n > 0 or m.n > 0
            then raise_error(concat('MP3 criteo: ', e.n_other, ' IDs not exact, ', q.n, ' booked_no_spend rows, ', m.n, ' campaign_map rows'))
            else concat('MP3 pass: ', e.n, ' CRM IDs, all exact; no booked_no_spend row; campaign_map empty') end as mp3_criteo
from (select count(*) n, count_if(map_method <> 'exact') n_other from campaign_map_effective) e
cross join (select count_if(side = 'booked_no_spend') n from unmatched_campaigns) q
cross join (select count(*) n from campaign_map) m;

-- MP4. Audit: every campaign_map row has method, approver and time. No auto: row unless the auto-approve threshold is set.
select case when count_if(method is null or approved_by is null or approved_at is null) > 0
              then raise_error('MP4 campaign_map has rows without method, approved_by or approved_at')
            when {{map_auto_approve_threshold}} = '' and count_if(approved_by like 'auto:%') > 0
              then raise_error(concat('MP4 ', count_if(approved_by like 'auto:%'), ' auto-approved rows while map_auto_approve_threshold is empty'))
            else concat('MP4 pass: ', count(*), ' campaign_map rows, all with method, approver and time; ', count_if(approved_by like 'auto:%'), ' auto-approved') end as mp4_audit
from campaign_map;

-- MP6. campaign_map_effective has one row per distinct non-NULL booked campaign ID.
select case when e.n <> e.n_distinct or e.n <> b.n
            then raise_error(concat('MP6 campaign_map_effective has ', e.n, ' rows (', e.n_distinct, ' distinct), input has ', b.n, ' booked campaign IDs'))
            else concat('MP6 pass: ', e.n, ' CRM campaign IDs, one row each') end as mp6_one_row_each
from (select count(*) n, count(distinct crm_campaign_id) n_distinct from campaign_map_effective) e
cross join (select count(distinct campaign_id) n from input_booked_conversions where campaign_id is not null) b;
