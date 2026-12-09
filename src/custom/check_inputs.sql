-- Custom dataset: nothing is loaded. This checks that your three input tables or views exist in the target schema
-- and are not empty (contract: docs/input-contract.md). A missing table fails here with TABLE_OR_VIEW_NOT_FOUND.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

select case when s.n = 0 then raise_error('input_spend is empty')
            when p.n = 0 then raise_error('input_platform_conversions is empty')
            when b.n = 0 then raise_error('input_booked_conversions is empty')
            else concat('inputs found: input_spend ', s.n, ' rows, input_platform_conversions ', p.n,
                        ' rows, input_booked_conversions ', b.n, ' rows') end as input_check
from (select count(*) n from input_spend) s
cross join (select count(*) n from input_platform_conversions) p
cross join (select count(*) n from input_booked_conversions) b;
