-- Cancel an accepted plan. The only update of plan_ledger in this project: it sets status, cancelled_by and
-- cancelled_at. A cancelled plan drops out of plan_to_execute and the readout. Its rows stay.
-- Parameter: plan_id.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

update plan_ledger set status = 'cancelled', cancelled_by = current_user(), cancelled_at = current_timestamp()
where plan_id = {{plan_id}} and status = 'accepted';
