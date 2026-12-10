# Findings: Criteo case study

Source: the `criteo` bundle target (schema `workspace.next_dollar`). Every figure comes from `campaign_economics`, `attribution_swing`, `scenario_summary` or `response_curves`, and can be re-run with the functions, e.g. `budget_summary(0, 0.5, 1.5, 0.5, 'platform', 0.1)`. See `loss_vs_reference_plan` and `share_of_gain_kept`.

Spend is in cost units, not a currency: Criteo's `cost` field is a transformed price ([data notes](data-notes.md#cost-units)). The build indexes it so the 31-day total across all 675 campaigns is 1M cost units. Platform = every conversion after a click. Booked = conversions the advertiser credited to Criteo, which is the advertiser's attribution, not proven incrementality. Plans cover the 487 campaigns with at least 30 booked conversions (941K cost units of spend, average booked CPA 4.04 cost units). The central case is b = 0.5; b = 0.3 and 0.7 bracket it.

## 1. The platform count and the books disagree at the margin

- The advertiser credited 54% of post-click conversions (236,331 of 435,810).
- Among the 487 planned campaigns the share ran from 30% (10th percentile) to 79% (90th). Across all 675 it ran from 25% to 77%.
- 75 campaigns (197K cost units of spend) rank better on platform CPA than on booked CPA. 83 (161K) rank worse.
- The two CPAs correlate at 0.90. 158 of 487 campaigns change CPA quartile; 12 move two or more quartiles.

## 2. Planning on the platform count costs under 1% here

Plan the whole budget plus 10% on platform numbers and score it on booked conversions. At b = 0.5 it books 271,877 against 273,894 for the booked-led plan: 2,017 fewer, or 0.7%. The range is 0.5% (b = 0.3) to 1.0% (b = 0.7). The platform-led plan keeps 95% of the booked-led plan's gain. The loss exists before any new money: at the current budget it is 2,466. The extra 10% does not add to it.

An earlier version of this page said the next 10% bought 39% to 43% fewer booked conversions. That number divided the whole-budget loss by the gain from the new money alone. It was wrong.

## 3. What the model says the next 10% costs

At b = 0.5 the model prices the next 10% at 18.95 cost units per booked conversion, against a 4.04 average (31.29 at b = 0.3, 13.63 at b = 0.7). Most of this ratio is assumption. With one curve, every campaign's marginal cost is its average cost divided by b. The rest comes from the caps: 385 of 487 campaigns sit on a cap (302 at 150%, 83 at 50%), so new money goes to weaker campaigns. Treat the number as the model's price, not a measurement.

## 4. Response curves cannot be estimated from one month

Only 27 of 487 campaigns had enough clean day-to-day spend variation to fit b with a standard error under 0.1. 342 were too noisy and 117 had too few days. On the synthetic sample, where spend was varied at random, the same fit recovers the planted b (median error 0.037, 92% interval coverage). The difference is the point: in reporting data spend follows demand, so curves need experiments or an MMM, not a regression on reporting data.

## Illustrations (depend on the assumed curve)

- Rebalancing the current budget adds 35,799 booked conversions (+15%) at b = 0.5 (20,197 at b = 0.3; 53,328 at b = 0.7).
- A 16% budget cut, rebalanced, still beats today: `budget_summary(-150000)` gives 258,479 booked conversions against 233,130.

These come from the curve assumption and from treating separate advertisers as one portfolio. Treat them as illustrations, not findings.

## What the truth scoring adds

On the synthetic data, plans are scored against planted response curves the planner cannot see; the README table and [truth-scoring.md](truth-scoring.md) show the results, including a case where the method loses money. The Criteo curves are unknown, so the same scoring cannot be run on Criteo.

## Limits

- Campaigns are separate anonymized advertisers; the portfolio view is a method demo.
- The 50% to 150% caps stand in for "no new auctions". Past them, the data says nothing.
- A live holdout test would have to confirm any move before money shifts.
