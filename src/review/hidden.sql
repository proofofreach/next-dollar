-- Synthetic only. The planner never sees these campaign response curves.
select to_json(collect_list(struct(campaign_id, s0, v0, kappa))) as snapshot
from sample_truth_curves where world = 'hill_saturated_winners'
