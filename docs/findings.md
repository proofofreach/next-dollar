# Findings: Criteo case study

Source: the `criteo` bundle target (schema `workspace.next_dollar`). Every figure comes from `campaign_economics`, `attribution_swing`, `scenario_summary` or `response_curves`, and can be re-run with the functions, e.g. `budget_summary(0, 0.5, 1.5, 0.5, 'platform', 0.1)`.

Spend is indexed: the 30-day total across all 675 campaigns is $1M. Platform = every conversion after a click. Booked = conversions the advertiser credited to Criteo, which is the advertiser's attribution, not proven incrementality. Plans cover the 487 campaigns with at least 30 booked conversions ($941K of spend, average booked CPA $4.04). The central case is b = 0.5; b = 0.3 and 0.7 bracket it.

## 1. The platform count and the books disagree at the margin

- The advertiser credited 54% of post-click conversions (236,331 of 435,810).
- The share ran from 26% to 77% between the 10th- and 90th-percentile campaigns.
- 75 campaigns ($197K of spend) rank better on platform CPA than on booked CPA. 83 ($161K) rank worse.

## 2. Optimizing on the platform count wastes new money

The next 10% of budget ($94K), allocated on platform CPA and scored on booked conversions, buys 2,949 instead of 4,966 at b = 0.5: 41% fewer. The loss is 39% at b = 0.3 and 43% at b = 0.7.

## 3. The next dollar is expensive

After rebalancing, the next 10% costs $18.95 per booked conversion at b = 0.5, against a $4.04 average. The range is $13.63 (b = 0.7) to $31.29 (b = 0.3). The cheap conversions are already bought, and the best campaigns hit their caps first.

## 4. Response curves cannot be estimated from one month

Only 27 of 487 campaigns had enough clean day-to-day spend variation to fit b with a standard error under 0.1. 342 were too noisy and 117 had too few days. On the synthetic sample, where spend was varied at random, the same fit recovers the planted b (median error 0.048, 93% interval coverage). The difference is the point: real spend follows demand, so curves need experiments or an MMM, not a regression on reporting data.

## Illustrations (depend on the assumed curve)

- Rebalancing the current budget adds 35,799 booked conversions (+15%) at b = 0.5 (20,197 at b = 0.3; 53,328 at b = 0.7).
- A 16% budget cut, rebalanced, still beats today: `budget_summary(-150000)` gives 258,479 booked conversions against 233,130.

These come from the curve assumption and from treating separate advertisers as one portfolio. Treat them as illustrations, not findings.

## Limits

- Campaigns are separate anonymized advertisers; the portfolio view is a method demo.
- The 50% to 150% caps stand in for "no new auctions". Past them, the data says nothing.
- A live holdout test would have to confirm any move before real money shifts.
