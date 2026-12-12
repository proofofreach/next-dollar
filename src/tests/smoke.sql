-- Smoke test, run by every install (next_dollar_build). It checks that the tables the dashboard and the Genie agent
-- read exist and have the expected shape, that the live planning functions run, that the readiness report is complete
-- with no failed check, and that booked outcomes reach the model through the campaign map. One statement; it raises an
-- error on failure. The full suite (tests/test_*.sql) runs in the next_dollar_verify job.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when e.n = 0 then raise_error('SM1 campaign_economics is empty')
            when e.n_rel = 0 then raise_error('SM1 no reliable campaign (30 or more booked conversions)')
            when r.n <> 1 then raise_error(concat('SM2 run_settings has ', r.n, ' rows'))
            when s.n <> case r.primary_outcome when 'value' then 18 else 12 end then raise_error(concat('SM3 scenario_summary has ', s.n, ' rows'))
            when p.n <> e.n_rel then raise_error(concat('SM4 rebalance_plan has ', p.n, ' rows, expected ', e.n_rel))
            when b.n < 14 or b.n_null > 0 then raise_error(concat('SM5 brief_next_10pct has ', b.n, ' rows, ', b.n_null, ' without text'))
            when f.n <> e.n_rel then raise_error(concat('SM6 response_curves has ', f.n, ' rows, expected ', e.n_rel))
            when abs(m.spend - d.spend) > 0.01 then raise_error(concat('SM7 metric view spend ', m.spend, ' <> mature campaign_daily ', d.spend))
            when abs(l.ratio - 1.1) > 0.0005 then raise_error(concat('SM8 plan_budget(extra_pct => 0.10) spends ', l.ratio, ' x current'))
            when rr.n <> 12 or rr.n_fail > 0 then raise_error(concat('SM10 readiness_report has ', rr.n, ' rows and ', rr.n_fail, ' failed checks'))
            when abs(coalesce(cd.booked, 0) - coalesce(bm.booked, 0)) > 0.01
              then raise_error(concat('SM11 campaign_daily booked ', cd.booked, ' <> mapped booked input ', bm.booked))
            when lr.n < 0 or le.n < 0 or ev.n < 0 then raise_error('SM13 value-loop views')
            else concat('SM pass: ', e.n, ' campaigns (', e.n_rel, ' reliable); scenario_summary ', s.n, ' rows; brief ', b.n,
                        ' rows; value loop views ', lr.n, '/', le.n, '/', ev.n, ' rows; metric view spend ', format_number(m.spend, 2), '; plan_budget budget ratio ', round(l.ratio, 5),
                        '; readiness_report 12 checks, ', rr.n_warn, ' warn; booked through the map ', format_number(cd.booked, 2)) end as smoke
from (select count(*) n, count_if(reliable) n_rel from campaign_economics) e
cross join (select count(*) n, max(primary_outcome) primary_outcome from run_settings) r
cross join (select count(*) n from scenario_summary) s
cross join (select count(*) n from rebalance_plan) p
cross join (select count(*) n, count_if(text is null) n_null from brief_next_10pct) b
cross join (select count(*) n from response_curves) f
cross join (select MEASURE(`Spend`) spend from reconciliation_metrics) m
cross join (select sum(spend) spend from campaign_daily where mature) d
cross join (select sum(spend_after) / sum(spend_before) ratio from plan_budget(extra_pct => 0.10)) l
cross join (select count(*) n, count_if(status = 'fail') n_fail, count_if(status = 'warn') n_warn from readiness_report) rr
cross join (select sum(booked_conversions) booked from campaign_daily) cd
cross join (select sum(conversions) booked from input_booked_mapped where campaign_id is not null) bm
-- SM13: the three value-loop views exist and return without error (also with an empty ledger).
cross join (select count(*) n from plan_readout) lr
cross join (select count(*) n from plan_readout_lines) le
cross join (select count(*) n from response_evidence) ev;
