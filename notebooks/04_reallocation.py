# Databricks notebook source
# MAGIC %md
# MAGIC # Where should the next dollar go?
# MAGIC
# MAGIC Budget reallocation over the 487 campaigns with at least 30 credited conversions (94% of spend).
# MAGIC
# MAGIC **Method.** Each campaign gets a diminishing-returns curve anchored on its observed month:
# MAGIC `conversions(s) = c0 * (s / s0) ** b`. With `b < 1`, each extra dollar buys fewer conversions than the last.
# MAGIC The optimizer gives each dollar to the campaign with the lowest *marginal* CPA until the budget is spent,
# MAGIC so every funded campaign ends at the same marginal CPA. This is the formal version of
# MAGIC "move money from campaigns above target CPA to campaigns below it".
# MAGIC
# MAGIC **Limits, stated plainly.**
# MAGIC - `b` is an assumption, not an estimate. One month of data per campaign cannot identify a response curve. We show b = 0.3, 0.5 and 0.7.
# MAGIC - Each campaign stays between 50% and 150% of its current spend. Beyond that, the extra money would have to buy auctions the data never saw.
# MAGIC - Campaigns are separate advertisers in reality. Treating them as one portfolio is a method demo, not advice to any advertiser.
# MAGIC - Spend is indexed: the 30-day total is rescaled to $1M.
# MAGIC
# MAGIC **Scenarios.**
# MAGIC 1. `rebalance`: same budget, optimized on credited conversions.
# MAGIC 2. `next_100k`: budget + $100K, optimized on credited conversions.
# MAGIC 3. `next_100k_vendor_view`: budget + $100K, optimized on post-click conversions (the vendor report), then scored on credited conversions (the advertiser's books).

# COMMAND ----------

import numpy as np
import pandas as pd

SCHEMA = "workspace.next_dollar"
LO, HI = 0.5, 1.5
ELASTICITIES = [0.3, 0.5, 0.7]
EXTRA = 100_000

df = spark.table(f"{SCHEMA}.campaign_economics_gold").where("reliable").select(
    "campaign", "campaign_id", "spend_usd", "post_click_conversions", "credited_conversions"
).toPandas()
s0 = df.spend_usd.to_numpy()
print(len(df), "campaigns, spend", round(s0.sum()))

# COMMAND ----------

def allocate(c0, s0, budget, b, lo=LO, hi=HI):
    """Maximize sum c0*(s/s0)^b subject to sum s = budget and lo*s0 <= s <= hi*s0.
    KKT: every unclipped campaign has the same marginal return lam. Solve for lam by bisection in log space."""
    lo_s, hi_s = lo * s0, hi * s0
    if not (lo_s.sum() <= budget <= hi_s.sum()):
        raise ValueError("budget outside feasible range")

    def spend_at(lam):
        # marginal return b*c0*s^(b-1)/s0^b = lam  ->  s = s0 * (b*c0/(lam*s0))^(1/(1-b))
        s = s0 * (b * c0 / (lam * s0)) ** (1 / (1 - b))
        return np.clip(s, lo_s, hi_s)

    a, z = 1e-12, 1e6
    for _ in range(200):
        m = np.sqrt(a * z)
        if spend_at(m).sum() > budget:
            a = m
        else:
            z = m
    s = spend_at(np.sqrt(a * z))
    return s * budget / s.sum()  # remove bisection residue (< 1e-9 relative)


def conversions(c0, s0, s, b):
    return c0 * (s / s0) ** b

# COMMAND ----------

plans, summary = [], []
cr0 = df.credited_conversions.to_numpy()
pc0 = df.post_click_conversions.to_numpy()
base_budget = s0.sum()

for b in ELASTICITIES:
    for scenario, budget, objective in [
        ("rebalance", base_budget, cr0),
        ("next_100k", base_budget + EXTRA, cr0),
        ("next_100k_vendor_view", base_budget + EXTRA, pc0),
    ]:
        s = allocate(objective, s0, budget, b)
        cr1 = conversions(cr0, s0, s, b)
        pc1 = conversions(pc0, s0, s, b)
        plans.append(pd.DataFrame({
            "scenario": scenario, "elasticity": b,
            "campaign": df.campaign, "campaign_id": df.campaign_id,
            "spend_before": s0, "spend_after": s, "spend_change": s - s0,
            "credited_before": cr0, "credited_after": cr1,
            "post_click_before": pc0, "post_click_after": pc1,
        }))
        summary.append({
            "scenario": scenario, "elasticity": b,
            "optimized_on": "post_click" if objective is pc0 else "credited",
            "budget_before": base_budget, "budget_after": budget,
            "credited_before": cr0.sum(), "credited_after": cr1.sum(),
            "post_click_before": pc0.sum(), "post_click_after": pc1.sum(),
            "campaigns_cut": int((s < s0 * 0.999).sum()),
            "campaigns_raised": int((s > s0 * 1.001).sum()),
            "dollars_moved": float(np.clip(s0 - s, 0, None).sum()),
        })

plan = pd.concat(plans, ignore_index=True)
plan["cpa_credited_before"] = plan.spend_before / plan.credited_before
plan["marginal_cpa_credited_after"] = plan.spend_after / (plan.elasticity * plan.credited_after)

summ = pd.DataFrame(summary)
summ["extra_credited"] = summ.credited_after - summ.credited_before
summ["extra_spend"] = summ.budget_after - summ.budget_before
summ["incremental_cpa_credited"] = np.where(summ.extra_spend > 0, summ.extra_spend / summ.extra_credited, np.nan)
summ["avg_cpa_credited_after"] = summ.budget_after / summ.credited_after
# The true price of the next $100K: compare with rebalancing the same budget first, not with today's plan.
reb = summ[summ.scenario == "rebalance"].set_index("elasticity").credited_after
summ["extra_credited_vs_rebalance"] = np.where(summ.extra_spend > 0, summ.credited_after - summ.elasticity.map(reb), np.nan)
summ["marginal_cpa_next_100k"] = np.where(summ.extra_spend > 0, summ.extra_spend / summ.extra_credited_vs_rebalance, np.nan)
display(summ)

# COMMAND ----------

# The cost of trusting the vendor report: same $100K, different objective, scored on the advertiser's books.
pivot = summ[summ.scenario.str.startswith("next_100k")].pivot(index="elasticity", columns="scenario", values="extra_credited")
pivot["credited_lost_by_vendor_view"] = pivot["next_100k"] - pivot["next_100k_vendor_view"]
pivot["share_of_gain_lost"] = pivot["credited_lost_by_vendor_view"] / pivot["next_100k"]
display(pivot.reset_index())

# COMMAND ----------

spark.createDataFrame(plan).write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(f"{SCHEMA}.reallocation_plan_gold")
spark.createDataFrame(summ).write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(f"{SCHEMA}.reallocation_summary_gold")

spark.sql(f"""comment on table {SCHEMA}.reallocation_plan_gold is
'Per-campaign spend before and after each scenario. elasticity b is assumed (0.3/0.5/0.7): conversions = c0*(spend/spend0)^b. Spend bounded to 50-150% of current. spend is indexed (30-day total = $1M). Use elasticity = 0.5 as the central case.'""")
spark.sql(f"""comment on table {SCHEMA}.reallocation_summary_gold is
'One row per scenario and elasticity. rebalance = same budget; next_100k = +$100K optimized on credited conversions; next_100k_vendor_view = +$100K optimized on post-click conversions, scored on credited. Use elasticity = 0.5 as the central case.'""")
