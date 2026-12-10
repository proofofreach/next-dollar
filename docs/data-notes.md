# Data notes (profiled locally with DuckDB, 2026-12-07)

The campaign-level figures in the last section come from the workspace tables (`workspace.next_dollar`), checked 2026-12-08.

Source: `criteo/criteo-attribution-dataset` on Hugging Face, commit `904188a`.
SHA256 `94ac7a465564349bc7ba008602211d5990a3c53cc133abc0aadef61ea2391a98` (matches the published hash).

## Shape

| Measure | Value |
|---|---|
| Impressions | 16,468,027 |
| Campaigns | 675 |
| Users | 6,142,256 |
| Clicks | 5,947,563 |
| Distinct `conversion_id` | 435,810 |
| Conversions with Criteo credit | 236,331 (54%) |
| Total cost (transformed units) | 4,829.34 |

The dataset README says "45K conversions". The file has 435,810 distinct conversion IDs. Treat the README figure as wrong or stale, and use the file.

## Cost units

Criteo's `cost` is not money. The dataset page describes `cost` as "the price paid by Criteo for this display (disclaimer: not the real price, only a transformed version of it)", and `cpo` the same way ([Criteo AI Lab, Criteo Attribution Modeling for Bidding Dataset](https://ailab.criteo.com/criteo-attribution-modeling-bidding-dataset/), read 2026-12-10). The paper (Diemert et al. 2017, [arXiv:1707.06409](https://arxiv.org/abs/1707.06409)) gives no unit either. So the `criteo` target sets `currency: none`, the build indexes total spend to 1,000,000 cost units, and every cost in these notes, `docs/findings.md`, the dashboard and the Genie agent is in cost units, not dollars.

## What the fields mean in practice

- `conversion = 1` appears only on clicked impressions. There is no view-through signal.
- 99.3% of conversions touch one campaign only (2,849 touch two, 10 touch three). Campaigns look like separate advertisers.
- `attribution` is set per impression. It says whether the advertiser credited the conversion to Criteo, not which Criteo campaign gets the credit. 46% of conversions get no Criteo credit, so another channel won them.

## Consequence for the attribution comparison

An equal-credit split across clicks inside a path changes almost nothing at campaign level, because paths rarely cross campaigns. The comparison with real signal is:

- **Post-click view:** every conversion that followed a click (what the vendor's own reporting tends to show).
- **Credited view:** only conversions the advertiser credited to Criteo (what the advertiser pays for and trusts).

Among the 487 campaigns with at least 30 credited conversions (94% of spend):

- Credited share of post-click conversions: p10 30%, median 52%, p90 79%.
- 158 of 487 campaigns change CPA quartile between the two views; 12 move two or more quartiles.
- CPA correlation between views: 0.90. The two views rank most campaigns alike.
