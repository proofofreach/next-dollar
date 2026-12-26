# Databricks notebook source
# MAGIC %md
# MAGIC # Company setup
# MAGIC
# MAGIC **Already built?** Open the <a href="$./01_budget_review">read-only budget review</a> to compare plans and check the downside.
# MAGIC
# MAGIC **For analysts.** Connect daily spend, platform conversions and CRM outcomes in a separate company schema. Work through steps 1–5 in order. Use only the widgets with the current step number.
# MAGIC
# MAGIC **Stop after step 5.** Check the dates and totals, then send the Budget review dashboard link to your buyer. Use step 6 only for an approved plan. For a sample, open <a href="$./00_START_HERE">Start here</a>.
# MAGIC
# MAGIC - Leave **6 Accept the plan** at `no` for review. Reset write switches after each step.
# MAGIC - Steps 3 and 4 recompute the check and proposal tables. They change no decision and no plan.
# MAGIC - You write no SQL. Each step shows what it will do before you set its switch to `yes`.
# MAGIC
# MAGIC Booked outcomes are your own attribution. The plans show where booked outcomes respond to spend. They do not show incrementality.

# COMMAND ----------

# Setup: widgets and the runner module (src/nd_runner.py). This cell writes nothing.
import os
import sys

from databricks.sdk import WorkspaceClient

sys.path.insert(0, os.path.join(os.getcwd(), "src"))
import nd_runner  # noqa: E402

w = WorkspaceClient()
NB_PATH = dbutils.notebook.entry_point.getDbutils().notebook().getContext().notebookPath().get()
IN_BUNDLE = "/.bundle/" in NB_PATH
TARGET = NB_PATH.split("/.bundle/")[1].split("/")[1] if IN_BUNDLE else "custom"

# Defaults: in a bundle deployment, the build job's parameters (the same values the job uses); else the custom target's.
JOB_DEFAULTS = {}
if IN_BUNDLE:
    for j in w.jobs.list(name=f"next-dollar build ({TARGET})"):
        JOB_DEFAULTS = {p.name: p.default for p in (w.jobs.get(j.job_id).settings.parameters or [])}
        break
BASE = dict(nd_runner.DEFAULTS, **nd_runner.CUSTOM_DEFAULTS) if not JOB_DEFAULTS else dict(nd_runner.DEFAULTS, **JOB_DEFAULTS)

warehouses = [f"{x.name} ({x.id})" for x in w.warehouses.list()] or ["(none)"]
YN = ["no", "yes"]
dbutils.widgets.text("catalog", BASE["catalog"], "1 Catalog")
dbutils.widgets.text("schema", BASE["schema"], "1 Schema")
dbutils.widgets.dropdown("warehouse", warehouses[0], warehouses, "1 Warehouse")
dbutils.widgets.dropdown("create_schema", "no", YN, "1 Create the schema")
for view, name in nd_runner.VIEW_TABLE_WIDGET.items():
    dbutils.widgets.text(name, "", f"2 {view.replace('input_', '').replace('_', ' ')} table")
dbutils.widgets.dropdown("create_views", "no", YN, "2 Create the views")
dbutils.widgets.text("maturity_days", BASE["maturity_days"], "3 maturity_days (auto or days)")
dbutils.widgets.dropdown("apply_mapping", "no", YN, "4 Apply the ticked choices")
dbutils.widgets.dropdown("build", "no", YN, "5 Build")
dbutils.widgets.text("plan_extra_pct", "0", "6 Budget change (0 = rebalance, 0.10 = +10%)")
dbutils.widgets.dropdown("plan_holdout", "stage half as a test", ["stage half as a test", "no holdout"], "6 Holdout")
dbutils.widgets.text("plan_effective_from", "", "6 Effective from (empty = the day after the data)")
dbutils.widgets.text("decided_by", "", "6 Decided by")
dbutils.widgets.dropdown("accept_plan", "no", YN, "6 Accept the plan")


def choices_now(table, col):
    try:
        return [r[0] for r in spark.sql(f"select distinct {col} from {table} where {col} is not null order by 1").collect()]
    except Exception:
        return []


def make_choice_widgets():
    CS0 = f"{dbutils.widgets.get('catalog')}.{dbutils.widgets.get('schema')}"
    approve = ["(none)", "(all suggested)"] + [c for c in choices_now(f"{CS0}.mapping_review_choices", "choice")][:1000]
    not_paid = ["(none)"] + [c for c in choices_now(f"{CS0}.mapping_review_choices", "campaign_choice")][:1000]
    dbutils.widgets.multiselect("approve", "(none)", approve, "4 Approve these links")
    dbutils.widgets.multiselect("not_paid", "(none)", not_paid, "4 Not paid media")
    return len(approve) - 2


make_choice_widgets()


def params():
    p = dict(BASE)
    p.update(catalog=dbutils.widgets.get("catalog"), schema=dbutils.widgets.get("schema"),
             maturity_days=dbutils.widgets.get("maturity_days").strip() or BASE["maturity_days"])
    return p


def runner():
    return nd_runner.Runner(spark, params())


CS = f"{dbutils.widgets.get('catalog')}.{dbutils.widgets.get('schema')}"
if dbutils.widgets.get("schema").strip().lower().startswith("next_dollar_sample_"):
    raise ValueError("This schema is reserved for the Start Here sample. Choose a separate company schema.")
SUMMARY = {"schema": CS}  # returned as the notebook's exit value at the end (used by scripts/test_first_run.sh)
WAREHOUSE_ID = dbutils.widgets.get("warehouse").rsplit("(", 1)[-1].rstrip(")")
print(f"Target {TARGET}{' (bundle deployment)' if IN_BUNDLE else ' (no bundle: reduced install)'}; schema {CS}; warehouse {WAREHOUSE_ID}")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 1 Where
# MAGIC Set **1 Catalog**, **1 Schema** and **1 Warehouse**. Set **1 Create the schema** to `yes` if the schema does not exist.

# COMMAND ----------

schema_exists = spark.catalog.databaseExists(CS)
if schema_exists:
    print(f"Schema {CS} exists.")
elif dbutils.widgets.get("create_schema") == "yes":
    spark.sql(f"create schema if not exists {CS} comment 'Next dollar: your own data'")
    schema_exists = True
    print(f"Created schema {CS}.")
else:
    print(f"Schema {CS} does not exist. Set '1 Create the schema' to yes and run this cell again.")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 2 Your tables
# MAGIC Name your source tables (`catalog.schema.table`). Leave a widget empty if you made that `input_*` view yourself. The cell matches columns by name and type to the [input contract](docs/input-contract.md), shows each `create view` statement and a preview with totals. Check them. Then set **2 Create the views** to `yes`. A column it cannot match shows as `<fill in>`; fix the source or make that view yourself.

# COMMAND ----------

import pyspark.sql.functions as F  # noqa: E402

plan_views = {}
for view, wname in nd_runner.VIEW_TABLE_WIDGET.items():
    src = dbutils.widgets.get(wname).strip()
    if not src:
        continue
    try:
        cols = [(f.name, f.dataType.simpleString()) for f in spark.table(src).schema.fields]
    except Exception as e:
        print(f"{view}: cannot read {src}: {str(e).splitlines()[0][:200]}")
        continue
    stmt, missing = nd_runner.view_statement(view, src, cols)
    plan_views[view] = (stmt, missing)
    print(f"-- {view}" + (f"  (cannot match: {', '.join(missing)})" if missing else ""))
    print(stmt.format(target=CS) + ";\n")
    if not missing:
        body = stmt.split("\nas ", 1)[1]
        df = spark.sql(body)
        nums = [c for c in ("spend", "conversions", "value") if c in df.columns]
        tot = df.agg(F.count(F.lit(1)).alias("rows"), *[F.sum(c).alias(f"sum_{c}") for c in nums]).collect()[0].asDict()
        print(f"   totals: {tot}")
        display(df.limit(5))


def existing(view):
    rows = spark.sql(f"select table_type, comment from {CS.split('.')[0]}.information_schema.tables where table_schema = '{CS.split('.')[1]}' and table_name = '{view}'").collect()
    return rows[0] if rows else None


if dbutils.widgets.get("create_views") == "yes" and schema_exists:
    for view, (stmt, missing) in plan_views.items():
        ex = existing(view)
        if missing:
            print(f"{view}: not created; fill in {', '.join(missing)} first.")
            continue
        if ex is not None and ex.table_type != "VIEW":
            # An empty table that the build made for an optional input holds nothing; any other table is kept.
            placeholder = (ex.comment or "").startswith("Optional input:") and spark.table(f"{CS}.{view}").count() == 0
            if not placeholder:
                print(f"{view}: a table with this name exists; it is kept. Drop or rename it to use a view.")
                continue
            spark.sql(f"drop table {CS}.{view}")
        spark.sql(stmt.format(target=CS))
        print(f"{view}: view created.")
elif plan_views:
    print("Nothing created. Set '2 Create the views' to yes to create them.")
else:
    print("No source table named. Using the input_* tables or views that already exist in the schema.")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 3 Readiness
# MAGIC The gate checks your inputs: 7 hard checks and 5 soft ones ([readiness.md](docs/readiness.md)). `maturity_days = auto` picks a starting value from a coarse scan. It is not a measured lag curve. Set the number yourself when you know your lag.

# COMMAND ----------


def inputs_ready():
    return all(spark.catalog.tableExists(f"{CS}.{t}") for t in ("input_spend", "input_platform_conversions", "input_booked_conversions"))


def show_report():
    display(spark.sql(f"""select case when status = 'pass' and value is null and check_id in ('crm_tieout', 'immature_cohorts')
                                 then 'not checked' else status end as status, check_id as check, detail, next_step as `next step` from {CS}.readiness_report
                          order by case status when 'fail' then 0 when 'warn' then 1 else 2 end, check_id"""))


def run_gate():
    try:
        runner().run_stage("gate")
        return True
    except Exception as e:
        msg = str(e)
        if "Readiness gate failed" in msg:
            print("The gate failed. The model will not build until each failed check passes:")
        else:
            print("The gate did not run: " + msg.splitlines()[0][:500])
            return False
        return False


def match_rate():
    try:
        return spark.sql(f"select value from {CS}.readiness_report where check_id = 'booked_match_rate'").collect()[0][0]
    except Exception:
        return None


if not inputs_ready():
    print("The three input views are missing. Do step 2 first.")
else:
    gate_ok = run_gate()
    if spark.catalog.tableExists(f"{CS}.readiness_report"):
        show_report()
    print(f"Gate {'passed' if gate_ok else 'did not pass'}. Booked match rate: {match_rate()}")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 4 Mapping
# MAGIC The cell proposes links from CRM campaigns to ad campaigns (names and UTM, then `ai_similarity` when it is on). It shows up to three candidates for each unmatched CRM campaign, largest first. Each choice reads `#rank | CRM name -> ad campaign name | confidence | share of booked`. Tick the right ones in **4 Approve these links**, or tick `(all suggested)` for every suggested link. Tick CRM campaigns that are not paid media (events, outbound) in **4 Not paid media**. Then set **4 Apply the ticked choices** to `yes`. Each row is stored with your user name. The proposals were calibrated on synthetic names; check them.

# COMMAND ----------

if not inputs_ready() or not spark.catalog.tableExists(f"{CS}.unmatched_campaigns"):
    print("Do steps 2 and 3 first.")
else:
    before = spark.sql(f"select choice from {CS}.mapping_review_choices").collect() if spark.catalog.tableExists(f"{CS}.mapping_review_choices") else []
    names_missing = spark.sql(f"""select
        (select count(*) from {CS}.input_source_campaigns) = 0
        or (select count(*) from {CS}.input_crm_campaigns) = 0 as names_missing""").collect()[0][0]
    if names_missing:
        print("No campaign names found. Proposals compare IDs only. Fill input_source_campaigns and input_crm_campaigns.")
    runner().run_stage("propose")
    spark.sql(nd_runner.CHOICES_SQL.format(CS=CS))
    after = spark.sql(f"select choice from {CS}.mapping_review_choices").collect()
    n_unmatched = spark.sql(f"select count(distinct crm_campaign_id) from {CS}.mapping_review_choices").collect()[0][0]
    n_sugg = spark.sql(f"select count_if(suggested) from {CS}.mapping_review_choices").collect()[0][0]
    print(f"{n_unmatched} unmatched CRM campaigns; {n_sugg} suggested links.")
    if sorted(r[0] for r in before) != sorted(r[0] for r in after):
        # The list changed: rebuild the two multiselect widgets in the next cell (a widget cannot be removed and made in one cell).
        dbutils.widgets.remove("approve")
        dbutils.widgets.remove("not_paid")
        print("The choice list changed. The next cell rebuilds it; tick again there.")
    display(spark.sql(f"select choice, suggested from {CS}.mapping_review_choices order by size_rank, rank"))

# COMMAND ----------

n_choices = make_choice_widgets()
approve = nd_runner.parse_ticks(dbutils.widgets.get("approve"))
not_paid = nd_runner.parse_ticks(dbutils.widgets.get("not_paid"))
print(f"{n_choices} choices. Ticked: {len(approve)} links, {len(not_paid)} not paid.")
if dbutils.widgets.get("apply_mapping") == "yes" and (approve or not_paid):
    rate0 = match_rate()
    # Two ticks for one CRM campaign stop the cell with a message (ValueError); nothing is written then.
    n_links, n_np, unknown = nd_runner.apply_mapping(spark, CS, approve, not_paid)
    SUMMARY.update(rate_before=rate0, links_added=n_links, not_paid_added=n_np)
    print(f"Added {n_links} links and {n_np} not-paid rows to campaign_map" + (f"; ignored {len(unknown)} choices not in the list" if unknown else "") + ".")
    run_gate()
    SUMMARY["rate_after"] = match_rate()
    print(f"Booked match rate: before {rate0}, after {SUMMARY['rate_after']}")
elif approve or not_paid:
    print("Nothing applied. Set '4 Apply the ticked choices' to yes.")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 5 Build
# MAGIC Set **5 Build** to `yes`. The build runs the gate again, then the model, the planner, the brief and a smoke test (about 2 minutes).

# COMMAND ----------

if dbutils.widgets.get("build") == "yes":
    built = False
    try:
        runner().run_stage("build")
        built = True
    except Exception as e:
        print("The build stopped: " + str(e).splitlines()[0][:500])
        if spark.catalog.tableExists(f"{CS}.readiness_report"):
            show_report()
    if built:
        links = nd_runner.publish(w, spark, CS, WAREHOUSE_ID, params(), TARGET, IN_BUNDLE, parent=os.path.dirname(NB_PATH))
        SUMMARY.update(built=True, links=links)
        print("Build complete. Review the dashboard and share its link with the buyer. Stop here for review only.")
        for k, v in links.items():
            print(f"{k}: {v}")
else:
    print("Set '5 Build' to yes to build.")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 6 Accept a plan
# MAGIC Accept the plan you will apply, so later builds can read whether the move worked ([value-loop.md](docs/value-loop.md)). Set **6 Budget change** (0 = move money between campaigns at the same total). With **stage half as a test**, the campaigns the plan moves are split at random into two halves: `move_now` (apply now) and `hold` (keep their spend; they are the comparison). The split balances campaign counts. Spend can rise or fall, even for a rebalance. Check the daily net change before accepting. The cell shows the staged plan first. Then set **6 Accept the plan** to `yes`. The plan is stored with your user name and the time. Use the rows shown for this plan ID.

# COMMAND ----------

import uuid  # noqa: E402

if not spark.catalog.tableExists(f"{CS}.rebalance_plan") or not spark.catalog.tableExists(f"{CS}.plan_ledger"):
    print("Do step 5 first.")
else:
    extra = float(dbutils.widgets.get("plan_extra_pct").strip() or 0)
    holdout = 0.5 if dbutils.widgets.get("plan_holdout").startswith("stage") else 0.0
    eff = dbutils.widgets.get("plan_effective_from").strip()
    rs = spark.sql(f"select as_of_date, current_user() as me from {CS}.run_settings").collect()[0]
    # The same arguments on the same build give the same plan ID, so running this cell again adds no second plan.
    plan_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"next-dollar|{CS}|{rs.as_of_date}|{extra}|{holdout}|{eff}|{rs.me}"))
    runner().run_stage("stage")  # creates the function plan_stage (src/loop/14_stage.sql); changes no table
    spark.sql(f"use {CS}")
    staged = spark.sql("select * from plan_stage(:p, :x, :h)", args={"p": plan_id, "x": extra, "h": holdout})
    staged.createOrReplaceTempView("nd_staged")
    display(spark.sql("""select arm, direction, count(*) as campaigns, round(sum(spend_per_day0), 2) as spend_per_day_now,
                                round(sum(spend_per_day0 * target_scale), 2) as spend_per_day_new,
                                round(sum(predicted_b05) - sum(booked0), 1) as predicted_change_booked_b05
                         from nd_staged group by all order by arm, direction"""))
    # Use the rounded daily amounts the buyer will see in plan_to_execute.
    t = spark.sql("""with changes as (
                        select round(spend_per_day0 * target_scale, 2) - round(spend_per_day0, 2) as delta,
                               round(spend_per_day0 * planned_spend_after / spend_before, 2) - round(spend_per_day0, 2) as full_delta
                        from nd_staged)
                     select sum(greatest(delta, 0)) as added, sum(greatest(-delta, 0)) as removed,
                            sum(delta) as net, sum(full_delta) as full_net from changes""").first()
    if t.net is None:
        raise ValueError("No campaigns to stage. Check the build and the 30-conversion threshold.")
    print(f"Per day, raises add {t.added:,.2f} and cuts release {t.removed:,.2f}. "
          f"Reallocated {min(t.added, t.removed):,.2f}. Net change {t.net:+,.2f} (full plan {t.full_net:+,.2f}).")
    if round(t.net - t.full_net, 2) != 0:
        print("This stage changes the total differently from the full plan. Check your spending limit before accepting.")
    if dbutils.widgets.get("accept_plan") == "yes":
        p = dict(params(), plan_id=plan_id, plan_extra_pct=str(extra), plan_holdout=str(holdout), plan_effective_from=eff,
                 decided_by=dbutils.widgets.get("decided_by").strip())
        nd_runner.Runner(spark, p).run_stage("accept")
        r = spark.sql(f"select plan_id, accepted_by, effective_from, read_after, status from {CS}.plan_ledger where plan_id = :p", args={"p": plan_id}).collect()[0]
        if r.status != "accepted":
            raise ValueError("This plan was cancelled. Check the ledger before choosing a new effective date.")
        print(f"Plan {r.plan_id} accepted by {r.accepted_by}. Apply it from {r.effective_from}. The booked read is possible from data date {r.read_after}.")
        SUMMARY.update(plan_id=plan_id)
        display(spark.sql(f"""select campaign_id, channel, arm, direction, round(spend_per_day0, 2) as current_spend_per_day,
                                    round(spend_per_day0 * target_scale, 2) as new_spend_per_day, round(target_scale, 4) as scale,
                                    effective_from, plan_id
                             from {CS}.plan_ledger_lines join {CS}.plan_ledger using (plan_id)
                             where plan_id = :p and status = 'accepted' order by arm, campaign_id""", args={"p": plan_id}))
    else:
        print("Nothing accepted. Set '6 Accept the plan' to yes to accept this plan.")

# COMMAND ----------

# MAGIC %md
# MAGIC ## 7 Monitoring
# MAGIC Three SQL alerts watch the match rate, the booked share and the spend pacing. A daily build keeps their tables fresh.

# COMMAND ----------

if IN_BUNDLE:
    print(f"Turn monitoring on from a terminal in the repo: scripts/monitor.sh on {TARGET.split('--')[0]}\nTurn it off: scripts/monitor.sh off {TARGET.split('--')[0]}")
else:
    print("This is the reduced install (no bundle): it has no jobs and no alerts. Install with scripts/install.sh to get them (docs/no-cli.md).")

# COMMAND ----------

import json  # noqa: E402

dbutils.notebook.exit(json.dumps(SUMMARY, default=str))
