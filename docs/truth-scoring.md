# Truth scoring

Synthetic data only. Source: the `demo` target, tables `sample_truth_curves`, `truth_plans`, `truth_oracle` and `truth_scores`, built by [src/sample/truth_scoring.sql](../src/sample/truth_scoring.sql).

## The idea

The planner sees only each campaign's totals and one assumed b. So its plans do not depend on the hidden curve. Truth scoring holds the plans fixed and swaps the hidden curve. Every hidden curve passes through the campaign's observed point: current spend and current pipeline. Each plan is scored by the pipeline it would book under the hidden curve.

The **oracle** knows the hidden curve of every campaign. It solves the same problem: the same budget and the same caps (50% to 150% of current spend).

**Share of attainable gain** = (plan − today) / (oracle − today), all under the hidden curve. 1.00 means the plan is as good as the oracle. 0 means it is no better than today. Below 0 means it is worse than today.

## The hidden curves (worlds)

- `power_b05`: every campaign has the curve the planner assumes, with b = 0.5. This is a calibration check. The shipped plan must match the oracle.
- `power_mixed_b`: the shape is right, but b differs per campaign (the planted `true_b`, 0.3 to 0.8). This is the default synthetic world.
- `hill_random`: the curve saturates, and how much it saturates is unrelated to efficiency.
- `hill_saturated_winners`: the curve saturates, and the most efficient campaigns are the most saturated. The planner cannot see this case.

The saturating curve is a Hill curve with slope 1: `v0 * (1 + kappa) * s / (kappa * s0 + s)`. Its local elasticity at current spend sets kappa.

## How the oracle works

At the best plan, every campaign that is not on a cap has the same marginal pipeline per unit of spend. The SQL builds a grid of 4,001 marginal values per world and finds the two grid points whose total spend brackets the budget. It interpolates between the two allocations, so the plan is feasible and spends the budget. Tests S8 to S10 check feasibility, that no plan beats the oracle, and that marginal values inside the caps agree within 1%.

## Results

Plans: `pro_rata` raises every campaign by 10%. `platform_led`, `booked_led` and `value_led` come from `plan_budget`, planned on leads, on opportunities and on pipeline. The shipped default is `value_led` at b = 0.5. Each cell is the share of attainable gain, with pipeline against today in brackets.

Add 10% to the budget (`next_10pct`):

| Hidden curve | pro_rata | platform_led | booked_led | value_led b = 0.5 (shipped) | value_led b = 0.3 / 0.7 | oracle vs today |
|---|---|---|---|---|---|---|
| `power_b05` | 0.39 (+4.9%) | -0.17 (-2.1%) | 0.89 (+11.2%) | 1.00 (+12.6%) | 1.00 / 1.00 | +12.6% |
| `power_mixed_b` | 0.34 (+5.4%) | -0.10 (-1.5%) | 0.82 (+13.1%) | 0.93 (+14.9%) | 0.93 / 0.94 | +15.9% |
| `hill_random` | 0.40 (+4.7%) | -0.27 (-3.1%) | 0.74 (+8.7%) | 0.87 (+10.2%) | 0.88 / 0.85 | +11.8% |
| `hill_saturated_winners` | 0.73 (+3.6%) | -0.13 (-0.6%) | 0.49 (+2.4%) | 0.49 (+2.4%) | 0.54 / 0.43 | +4.9% |

Rebalance the current budget (`rebalance`):

| Hidden curve | platform_led | booked_led | value_led b = 0.5 (shipped) | value_led b = 0.3 / 0.7 | oracle vs today |
|---|---|---|---|---|---|
| `power_b05` | -1.10 (-8.9%) | 0.81 (+6.5%) | 1.00 (+8.1%) | 0.99 / 0.99 | +8.1% |
| `power_mixed_b` | -0.82 (-9.2%) | 0.74 (+8.3%) | 0.86 (+9.7%) | 0.85 / 0.87 | +11.2% |
| `hill_random` | -1.26 (-10.0%) | 0.46 (+3.6%) | 0.76 (+6.0%) | 0.77 / 0.70 | +7.9% |
| `hill_saturated_winners` | -3.72 (-5.3%) | -1.28 (-1.8%) | -1.30 (-1.9%) | -1.05 / -1.70 | +1.4% |

What this shows:

- When the shape is right and only b is wrong, the shipped plan captures 86% (rebalance) to 93% (next 10%) of the attainable gain.
- When the curve saturates but saturation is unrelated to efficiency, it captures 76% to 87%.
- When the most efficient campaigns are the most saturated, the method fails. Rebalancing loses 1.9% of pipeline against doing nothing. With 10% more budget it captures 49%, and raising every campaign by 10% does better (73%). The method cannot see saturation. Only experiments or a fitted model can.
- Planning on lead counts is worse than doing nothing in every world here. That size is planted (the Content Syndication trap in the synthetic data). It shows the mechanism, not a typical loss. On the Criteo data the same comparison costs under 1%.

## Limits

- Synthetic data only. The Criteo curves are unknown, so this scoring cannot be run on Criteo.
- The hidden curves are planted, not learned from real accounts.
- The stress worlds change the hidden curve only. The daily data is not regenerated, because the planner reads only totals.
- A share is unstable when the attainable gain is small. Read it with the percent against today. In the saturated world the oracle gains only 1.4% when it rebalances.
