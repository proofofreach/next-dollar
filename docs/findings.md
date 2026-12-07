# Findings (workspace run, 2026-12-07)

Every figure below can be reproduced with the live functions in `sql/05_functions.sql`, for example `budget_summary(100000, 0.5, 1.5, 0.5, 'post_click')`.

Spend is indexed: the 30-day total is rescaled to $1M. The analysis covers the 487 campaigns with at least 30 credited conversions, which carry 94% of spend. The central case is elasticity b = 0.5; b = 0.3 and 0.7 bracket it.

## 1. The vendor report and the advertiser's books disagree at the margin

- The advertiser credited 54% of post-click conversions to Criteo (236,331 of 435,810).
- 75 campaigns ($197K of spend) rank better on the vendor's post-click CPA than on credited CPA. 83 campaigns ($161K) rank worse.
- Ten campaigns look at least two CPA quartiles better in the vendor report than they are.

## 2. Rebalance before you add budget

| b | Credited conversions gained by moving existing spend | Dollars moved |
|---|---|---|
| 0.3 | +20,198 (+8.7%) | $190K |
| 0.5 | +35,801 (+15.4%) | $201K |
| 0.7 | +53,329 (+22.9%) | $213K |

Each campaign stays within 50% to 150% of its current spend.

## 3. The next $100K is expensive

After rebalancing, the next $100K buys 5,248 credited conversions at b = 0.5. That is $19.06 per conversion, against a portfolio average of $4.23. The range is $13.70 (b = 0.7) to $31.47 (b = 0.3). The cheap conversions are already bought, and the best campaigns hit their caps first.

## 4. Optimizing on the vendor report wastes the new money

If the same $100K is allocated by post-click CPA and then scored on credited conversions, it buys 3,258 instead of 5,248 at b = 0.5. That is 38% fewer, at $30.69 per conversion instead of $19.06. The loss is 36% at b = 0.3 and 40% at b = 0.7.

## 5. A cut, rebalanced, still beats today

Cutting $150K (to $791K) and rebalancing what is left gives 258,479 credited conversions, against 233,129 today: +25,350 (+11%). The waste in the current plan is larger than the cut. Source: `budget_summary(-150000)`.

## Limits

- b is assumed, not estimated. One month per campaign cannot identify a response curve.
- The 50% to 150% bounds stand in for "no new auctions". Past them, the data says nothing.
- Campaigns are separate advertisers in reality. The portfolio view is a method demo.
- The gains in section 2 come from the curve assumption. A live test with holdouts would have to confirm them before money moves.
