# Databricks notebook source
# MAGIC %md
# MAGIC # Value-loop simulation (synthetic data only)
# MAGIC
# MAGIC Scores the value-loop reader and the loop itself against planted hidden curves (docs/value-loop.md, section "Simulation"). Run by the job `next_dollar_simulate` on the demo target, on demand. It reads the demo schema and writes `sim_reader_summary` and `sim_loop_summary` there.
# MAGIC
# MAGIC - Worlds: the four of `sample_truth_curves` (hidden value curves through each campaign's observed point) and `flat` (no response).
# MAGIC - Volumes: the demo's and one tenth. Seeds: 200. Cycles: 4 of 28 days. The baseline window has the demo's length.
# MAGIC - Noise: booked conversions are Poisson around the hidden curve; deal sizes are lognormal with sigma 1; each cycle has a common factor (lognormal, sigma 0.10) and each campaign a drift (normal, sigma 0.10). The baseline is observed with the same noise, so regression to the mean is present.
# MAGIC - Arms: (a) hold today's budget; (b) the shipped plan (b = 0.5) applied in full each cycle; (c) the loop: the staged plan, the reader, and the next plan with the measured b per channel, shrunk toward 0.5 (prior sd 0.15) and clipped to 0.1-0.9; (d) the oracle, which knows the hidden curves.
# MAGIC - The planner and the reader here are tied to the shipped SQL: on the data of `scripts/test_loop.sh` (table `sim_tie_readout`) this reader's b and se equal `plan_readout` within 1e-6, and this planner's plan equals `rebalance_plan` within 0.5% of spend per campaign. The notebook fails if either check fails.
# MAGIC
# MAGIC Only numpy and pandas. No AI.

# COMMAND ----------

import time
import zlib

import numpy as np
import pandas as pd

for k, v in {"catalog": "workspace", "schema": "next_dollar_demo", "seeds": "200", "cycles": "4"}.items():
    dbutils.widgets.text(k, v)
CS = f"{dbutils.widgets.get('catalog')}.{dbutils.widgets.get('schema')}"
SEEDS, CYCLES = int(dbutils.widgets.get("seeds")), int(dbutils.widgets.get("cycles"))
EVAL_DAYS = 28
T_TABLE = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145, 2.131,
           2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045, 2.042]
t0 = time.time()

# COMMAND ----------

# The reader: the estimator of readout_estimate (src/loop/10_loop.sql), vectorized over seeds.


def t_of(df):
    df = np.asarray(df)
    out = np.full(df.shape, 1.96)
    ok = (df >= 1) & (df <= 30)
    out[ok] = np.array(T_TABLE)[df[ok].astype(int) - 1]
    return out


def read_rows(n0, n1, ds, dy, z, direction, move, valid):
    """The estimator on arrays shaped (seeds, campaigns). direction: 0 raise, 1 cut, 2 none; move: True = move_now.
    Returns (seeds,) arrays b, se, t, compliance, n and status: 0 read, 1 not_enough_power, 2 not_enough_data,
    3 not_executed."""
    S = n0.shape[0]
    w = np.where(valid, 1.0 / (1.0 / np.where(valid, n0, 1) + 1.0 / np.where(valid, n1, 1)), 0.0)
    dst, dyt, zt = np.zeros_like(ds), np.zeros_like(dy), np.zeros_like(z)
    n_empty = np.zeros(S, int)
    for d in (0, 1):
        m = (direction == d) & valid
        W = (w * m).sum(1)
        has = W > 0
        for src, acc in ((ds, dst), (dy, dyt), (z, zt)):
            mean = np.where(has, (w * np.where(m, src, 0)).sum(1) / np.where(has, W, 1), 0)
            acc += np.where(m, src - mean[:, None], 0)
        nm, nh = (m & move).sum(1), (m & ~move).sum(1)
        n_empty += has & ((nm == 0) | (nh == 0))
    szy, szs, szz = (w * zt * dyt).sum(1), (w * zt * dst).sum(1), (w * zt * zt).sum(1)
    n = valid.sum(1)
    with np.errstate(divide="ignore", invalid="ignore"):
        b = szy / szs
        comp = szs / szz
        see = (w * (dyt - b[:, None] * dst) ** 2).sum(1)
        df = n - 3
        se = np.sqrt(np.maximum(1.0, see / df) * szz) / np.abs(szs)
    t = t_of(np.where(df > 0, df, 0))
    status = np.where(np.isfinite(comp) & (comp < 0.5), 3,
             np.where((n < 8) | (n_empty > 0) | ~np.isfinite(b), 2,
             np.where(t * se > 0.25, 1, 0)))
    return {"b": b, "se": se, "t": t, "compliance": comp, "n": n, "status": status}

# COMMAND ----------

# The planner: plan_budget (src/core/40_functions.sql) solved exactly. outcome_i = c0_i (s_i / s0_i)^b_i, caps
# [lo, hi] x the reference spend, total spend fixed. Every campaign inside its caps ends at the same marginal return.


def plan(c0, s_ref, s_cur, b, budget, lo=0.5, hi=1.5, iters=80):
    """c0: observed outcome at s_cur; b: (seeds, campaigns) or scalar; caps relative to s_ref. Returns spend."""
    b = np.broadcast_to(np.asarray(b, float), c0.shape)
    lo_s, hi_s = lo * s_ref, hi * s_ref

    def alloc(lam):
        with np.errstate(divide="ignore", over="ignore", invalid="ignore"):
            s = s_cur * np.power(np.maximum(b * c0, 0) / (lam[:, None] * s_cur), 1.0 / (1.0 - b))
        s = np.where(np.isfinite(s), s, hi_s)
        return np.clip(s, lo_s, hi_s)
    pos = c0 > 0
    with np.errstate(divide="ignore", invalid="ignore"):
        m_hi = np.where(pos, b * c0 / s_cur * np.power(np.maximum(lo_s, 0.01 * s_ref) / s_cur, b - 1), 0).max(1) * 4
        m_lo = np.where(pos, b * c0 / s_cur * np.power(hi_s / s_cur, b - 1), np.inf).min(1) / 4
    a, z = np.log(m_lo), np.log(m_hi)
    for _ in range(iters):
        mid = (a + z) / 2
        tot = alloc(np.exp(mid)).sum(1)
        a = np.where(tot > budget, mid, a)
        z = np.where(tot > budget, z, mid)
    sa, sz = alloc(np.exp(a)), alloc(np.exp(z))
    ta, tz = sa.sum(1), sz.sum(1)
    f = np.where(np.abs(ta - tz) > 0, (ta - budget) / np.where(np.abs(ta - tz) > 0, ta - tz, 1), 0)
    return sa + f[:, None] * (sz - sa)


# COMMAND ----------

# Tie-in 1: the planner equals rebalance_plan (plan_budget(0, 0.5, 1.5, 0.5) on the primary outcome) within 0.5%.
spark.sql(f"use {CS}")
eco = spark.sql("""select e.campaign_id, e.channel, e.spend, e.booked_conversions, e.booked_value, p.spend_after
                   from campaign_economics e join rebalance_plan p using (campaign_id) where e.reliable order by e.campaign_id""").toPandas()
primary = spark.sql("select primary_outcome, period_days from run_settings").collect()[0]
c0 = (eco.booked_value if primary.primary_outcome == "value" else eco.booked_conversions).to_numpy(float)[None, :]
s0 = eco.spend.to_numpy(float)[None, :]
mine = plan(c0, s0, s0, 0.5, s0.sum(1))
gap = np.abs(mine[0] - eco.spend_after.to_numpy()) / eco.spend.to_numpy()
print(f"tie-in planner: max gap {gap.max():.5f} of spend per campaign over {len(gap)} campaigns")
assert gap.max() <= 0.005, f"planner differs from rebalance_plan by {gap.max():.4f} of spend"

# Tie-in 2: the reader equals plan_readout on the data of scripts/test_loop.sh.
tie_ok = spark.catalog.tableExists(f"{CS}.sim_tie_readout")
assert tie_ok, "sim_tie_readout not found: run scripts/test_loop.sh first (it writes the tie-in data)"
tie = spark.table(f"{CS}.sim_tie_readout").toPandas()
rows = tie[tie.valid]
dirs = rows.direction.map({"raise": 0, "cut": 1}).to_numpy()[None]
r = read_rows(rows.n0.to_numpy()[None], rows.n1.to_numpy()[None], rows.ds.to_numpy()[None], rows.dy.to_numpy()[None],
              rows.z.to_numpy()[None], dirs, (rows.arm == "move_now").to_numpy()[None], np.ones((1, len(rows)), bool))
want_b, want_se = float(tie.plan_b.iloc[0]), float(tie.plan_se.iloc[0])
print(f"tie-in reader: b {r['b'][0]:.9f} vs plan_readout {want_b:.9f}; se {r['se'][0]:.9f} vs {want_se:.9f}")
assert abs(r["b"][0] - want_b) <= 1e-6 and abs(r["se"][0] - want_se) <= 1e-6, "reader differs from plan_readout"

# COMMAND ----------

# The worlds. Each hidden curve passes through the campaign's observed point (s0, v0) of the mature window.
curves = spark.sql("select * from sample_truth_curves order by world, campaign_id").toPandas()
ids = list(eco.campaign_id)
K = len(ids)
period = float(primary.period_days)
vpc = (eco.booked_value / eco.booked_conversions).to_numpy(float)  # value per booked conversion
chan = pd.factorize(eco.channel)[0]
WORLDS = {}
for wname, g in curves.groupby("world"):
    g = g.set_index("campaign_id").loc[ids]
    WORLDS[wname] = g
WORLDS["flat"] = WORLDS["power_b05"].assign(curve="flat")
S0 = eco.spend.to_numpy(float)  # spend over the mature window
V0 = eco.booked_value.to_numpy(float)


def value_curve(g, s):
    """Expected value over the mature window at spend s (same units as S0). s: (seeds, K)."""
    if g.curve.iloc[0] == "flat":
        return np.broadcast_to(V0, s.shape).copy()
    out = np.empty_like(s)
    pw = (g.curve == "power").to_numpy()
    bb, kk = g.b.to_numpy(float), g.kappa.to_numpy(float)
    out[:, pw] = V0[pw] * np.power(s[:, pw] / S0[pw], bb[pw])
    hl = ~pw
    out[:, hl] = V0[hl] * (1 + kk[hl]) * s[:, hl] / (kk[hl] * S0[hl] + s[:, hl])
    return out


def b_star_obs(g, s_from, s_to):
    """Noise-free log change of expected outcome between two spends (the b* input)."""
    return np.log(value_curve(g, s_to) / value_curve(g, s_from))


# COMMAND ----------


def simulate(wname, volume, seed0=0):
    g = WORLDS[wname]
    rng = np.random.default_rng(1000 + seed0 + zlib.crc32(wname.encode()) % 997 + int(volume * 100))
    S = SEEDS
    base_days, e_days = period, float(EVAL_DAYS)
    drift = np.ones((S, K))

    def observe(spend_rate, days, c_factor):
        """spend_rate: spend per day (S, K). Returns conversions and value observed over `days`."""
        lam_v = value_curve(g, spend_rate * period) / period * days * c_factor[:, None] * drift
        lam_n = lam_v / vpc * volume
        n = rng.poisson(np.maximum(lam_n, 0))
        # deal sizes: lognormal, sigma 1, mean vpc. Sum of n deals, drawn exactly.
        tot = np.zeros_like(lam_n)
        flat_n = n.ravel()
        draws = rng.lognormal(mean=0.0, sigma=1.0, size=int(flat_n.sum())) * np.exp(-0.5)
        idx = np.repeat(np.arange(flat_n.size), flat_n)
        np.add.at(tot.ravel(), idx, draws)
        return n.astype(float), tot * np.broadcast_to(vpc, n.shape) / volume

    def expected(spend_rate, c_factor):
        return (value_curve(g, spend_rate * period) / period * e_days * c_factor[:, None] * drift).sum(1)

    rate0 = np.broadcast_to(S0 / period, (S, K)).copy()
    budget = rate0.sum(1)
    # Baseline window B.
    n_b, v_b = observe(rate0, base_days, np.exp(rng.normal(0, 0.10, S)))
    state = {arm: {"rate": rate0.copy(), "n": n_b.copy(), "v": v_b.copy(), "days": base_days, "rate_obs": rate0.copy(), "ev": []}
             for arm in ("hold", "shipped", "loop", "oracle")}
    # Oracle: the best allocation under the hidden curve (no noise), same budget and caps.
    # The planner with each campaign's local exponent of the hidden curve, iterated to a fixed point.
    o_rate = rate0.copy()
    for _ in range(6):
        eps = 1e-4
        v1 = value_curve(g, o_rate * period * (1 + eps))
        v0_ = value_curve(g, o_rate * period)
        b_loc = np.clip(np.log(v1 / v0_) / np.log(1 + eps), 0.02, 0.98)
        o_rate = plan(v0_, rate0, o_rate, b_loc, budget)
    if wname == "flat":
        o_rate = rate0.copy()
    reads = []
    pool_num = np.zeros((S, chan.max() + 1)); pool_den = np.zeros((S, chan.max() + 1))
    for c in range(CYCLES):
        cf = np.exp(rng.normal(0, 0.10, S))
        drift = drift * (1 + rng.normal(0, 0.10, (S, K)))
        drift = np.maximum(drift, 0.05)
        for arm, st in state.items():
            if arm == "hold":
                new = rate0
            elif arm == "oracle":
                new = o_rate
            else:
                obs_rate = st["rate_obs"]
                c_obs = st["v"] / st["days"]  # observed value per day at obs_rate
                if arm == "shipped":
                    new = plan(c_obs, rate0, obs_rate, 0.5, budget)
                else:
                    prior_w = 1 / 0.15 ** 2
                    b_ch = np.clip((pool_num + 0.5 * prior_w) / (pool_den + prior_w), 0.1, 0.9)
                    full = plan(c_obs, rate0, obs_rate, b_ch[:, chan], budget)
                    scale = full / obs_rate
                    direction = np.where(scale >= 1.05, 0, np.where(scale <= 0.95, 1, 2))
                    # Stage: within raises and within cuts, alternate move_now and hold in a random order.
                    move = np.zeros((S, K), bool)
                    for d in (0, 1):
                        key = rng.random((S, K)) + np.where(direction == d, 0, 10)
                        order = np.argsort(key, axis=1)
                        rank = np.argsort(order, axis=1)
                        move |= (direction == d) & (rank % 2 == 1)
                    new = np.where(move, full, obs_rate)
                    st["stage"] = (move, scale, direction, obs_rate.copy(), st["n"].copy(), st["days"])
            n1, v1 = observe(new, e_days, cf)
            st["ev"].append(expected(new, cf))
            if arm == "loop":
                move, scale, direction, r0, n0, d0 = st["stage"]
                stg = (direction < 2)
                valid = stg & (n0 >= 30) & (n1 >= 5)
                ds = np.log(new / r0)
                dy = np.log((np.maximum(n1, 1e-9) / e_days) / (np.maximum(n0, 1e-9) / d0))
                z = np.where(move, np.log(np.maximum(scale, 1e-9)), 0.0)
                # Noise-free b*: the same formula with dy from the hidden curve (conversions are value / vpc).
                dy_star = b_star_obs(g, r0 * period, new * period)
                res = read_rows(n0, n1, ds, dy, z, direction, move, valid)
                star = read_rows(n0, n1, ds, dy_star, z, direction, move, valid)
                reads.append({"cycle": c, **{k: v for k, v in res.items()}, "b_star": star["b"]})
                # Per channel pooled evidence (C6 input): channels with an estimate and compliance >= 0.5.
                for ch in range(chan.max() + 1):
                    m = valid & (chan == ch)[None, :]
                    rc = read_rows(n0, n1, ds, dy, z, direction, move, m)
                    ok = np.isfinite(rc["b"]) & np.isfinite(rc["se"]) & (rc["n"] >= 8) & (rc["status"] != 3)
                    wgt = np.where(ok, 1 / np.where(ok, rc["se"], 1) ** 2, 0)
                    pool_num[:, ch] += np.where(ok, rc["b"], 0) * wgt
                    pool_den[:, ch] += wgt
            st["rate"], st["rate_obs"], st["n"], st["v"], st["days"] = new, new, n1, v1, e_days
    return state, reads


# COMMAND ----------

reader_rows, loop_rows = [], []
for wname in ["power_b05", "power_mixed_b", "hill_random", "hill_saturated_winners", "flat"]:
    for vol_name, vol in (("demo", 1.0), ("one_tenth", 0.1)):
        state, reads = simulate(wname, vol)
        # Reader: every cycle's read is one test.
        b = np.concatenate([r["b"] for r in reads]); se = np.concatenate([r["se"] for r in reads])
        t = np.concatenate([r["t"] for r in reads]); stt = np.concatenate([r["status"] for r in reads])
        bs = np.concatenate([r["b_star"] for r in reads])
        est = stt <= 1  # read or not_enough_power: an interval exists
        lo, hi = b - t * se, b + t * se
        cover = np.mean((lo[est] <= bs[est]) & (bs[est] <= hi[est])) if est.any() else np.nan
        fp = np.mean((lo[est] > 0) | (hi[est] < 0)) if est.any() else np.nan
        reader_rows.append({"world": wname, "volume": vol_name, "n_tests": int(len(b)), "n_with_interval": int(est.sum()),
                            "coverage_b_star": float(cover), "false_positive_rate": float(fp) if wname == "flat" else None,
                            "share_read": float(np.mean(stt == 0)), "share_not_enough_power": float(np.mean(stt == 1)),
                            "share_not_enough_data": float(np.mean(stt == 2)), "share_not_executed": float(np.mean(stt == 3)),
                            "median_half_width": float(np.median((t * se)[est])) if est.any() else None})
        hold = np.sum(state["hold"]["ev"], axis=0)
        for arm in ("shipped", "loop", "oracle"):
            tot = np.sum(state[arm]["ev"], axis=0)
            gain = tot / hold - 1
            loop_rows.append({"world": wname, "volume": vol_name, "arm": arm, "median_gain_vs_hold": float(np.median(gain)),
                              "share_at_or_above_hold": float(np.mean(tot >= hold - 1e-9)), "seeds": SEEDS, "cycles": CYCLES})
        print(f"{wname:24s} {vol_name:9s} coverage {cover:.3f} read {np.mean(stt == 0):.2f} power {np.mean(stt == 1):.2f} "
              + " ".join(f"{r['arm']} {r['median_gain_vs_hold']:+.4f}" for r in loop_rows[-3:]) + f"  ({time.time() - t0:.0f}s)")

# COMMAND ----------

rd = pd.DataFrame(reader_rows)
lp = pd.DataFrame(loop_rows)
spark.createDataFrame(rd).write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(f"{CS}.sim_reader_summary")
spark.createDataFrame(lp).write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(f"{CS}.sim_loop_summary")
spark.sql(f"comment on table {CS}.sim_reader_summary is 'Synthetic data only: value-loop reader calibration per world and volume (src/sim/loop_simulation.py). coverage_b_star = share of tests whose interval covers b*; false_positive_rate (flat world) = share whose interval leaves out 0.'")
spark.sql(f"comment on table {CS}.sim_loop_summary is 'Synthetic data only: cumulative expected booked value over the cycles, per world, volume and arm, against holding today''s budget (src/sim/loop_simulation.py).'")
display(rd)
display(lp)
print(f"done in {time.time() - t0:.0f}s")
