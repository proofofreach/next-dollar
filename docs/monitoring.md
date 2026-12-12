# Monitoring

Next Dollar uses native Databricks features to watch the data after install: three SQL alerts with a daily build, and optional anomaly detection on your source schema. Both are off by default.

## SQL alerts

The bundle creates three SQL alerts (v2) per target, **paused**. Each has one subscriber: the user who installed the bundle (`${workspace.current_user.userName}`). A paused alert sends nothing ([SQL alerts](https://docs.databricks.com/aws/en/sql/user/alerts/); bundle resource `alerts`, P8, [bundle resources](https://docs.databricks.com/aws/en/dev-tools/bundles/resources#alerts)). Each runs daily at 07:00 UTC on the SQL warehouse once you turn it on.

| Alert | Query | Fires when |
|---|---|---|
| `Next dollar: booked match rate (<target>)` | `value` of `booked_match_rate` in `readiness_report` | below 0.90 |
| `Next dollar: booked share drift (<target>)` | Booked share of the newest 4 weeks ÷ that of the 8 weeks before, minus 1, from the `reconciliation_metrics` metric view. Each block's share is recomputed from summed booked and platform conversions, not averaged from weekly shares. | absolute value above 0.20 |
| `Next dollar: spend pacing (<target>)` | Spend of the newest 7 days ÷ (spend of the 28 days before ÷ 4), minus 1, from `campaign_daily` | absolute value above 0.25 |

The thresholds are starting points, not findings. Tune them to your data.

Pacing reads `campaign_daily`, not the metric view. The metric view leaves out the newest `maturity_days` days, and pacing is about those days. The drift alert reads the metric view, so it compares mature weeks only.

Values on 2026-12-10, after the build (unchanged from 2026-12-09):

| Target | match rate | drift | pacing gap |
|---|---|---|---|
| `demo` | 0.979 | 0.006 | 0.011 |
| `criteo` | 1.000 | 0.446 | 1.000 |
| `custom` (the demo data loaded as your own tables, `maturity_days` 0) | 1.000 | 0.677 | 0.011 |

The synthetic demo data is static, so the demo alerts will not change state. On `criteo` the drift and pacing alerts would fire: its conversion dates run 30 days past the last spend day, so the newest week has no spend, and the late weeks have few platform conversions. That is the shape of the public dataset, not a change in it. On the `custom` example the drift alert would fire, because with `maturity_days` 0 the newest weeks hold booked outcomes that have not arrived yet. The readiness gate warns about the same thing (`immature_cohorts`).

### Turn them on with one command

```bash
scripts/monitor.sh on demo    # alerts and the daily build on
scripts/monitor.sh off demo   # both off
```

`scripts/monitor.sh` saves `alert_pause_status` and `build_pause_status` in `.databricks/bundle/<target>/variable-overrides.json` and deploys. It runs no build. It prints the three alert links and the next build time. A later `scripts/install.sh` keeps the choice.

- **The daily build.** `next_dollar_build` runs daily at 06:00 UTC, one hour before the alerts, while monitoring is on. Without it, an alert reads tables that never change. Each build uses warehouse time every day: about 90 to 120 s per target on the 2X-Small warehouse of Free Edition, which counts against its daily quota. On a paid workspace it is billed as SQL warehouse time.
- **Email.** Databricks sends alert notifications by email to the installing user. Nothing else is sent, and nothing leaves the workspace except these notifications. To add someone, add a subscriber in the alert's page or under `evaluation.notification.subscriptions` in `databricks.yml`.

Creating an alert does not run its query. So the bundle creates the alerts on the first deploy, before the build has made the tables they read (verified on a fresh schema on 2026-12-09).

## Anomaly detection on your source schema (optional)

Anomaly detection checks each table in a schema for freshness and completeness (P10, [Anomaly detection](https://docs.databricks.com/aws/en/data-quality-monitoring/anomaly-detection/)). Point it at the schema that holds your **source** tables: the connector output your `input_*` views read. It does not monitor views, so it cannot watch the `input_*` views, and the accelerator's own tables are rebuilt on every run. The bundle does not create it, because the bundle does not own your source schema.

```bash
scripts/enable_anomaly_detection.sh <catalog.schema>            # turn on
scripts/enable_anomaly_detection.sh <catalog.schema> --disable  # turn off
```

The script looks up the schema ID and calls `databricks data-quality create-monitor` with `object_type: schema` and `anomaly_detection_config: {}`. It refuses the accelerator's own schemas. It needs `MANAGE` on the schema or its catalog.

- Results: Catalog Explorer, and the system table `system.data_quality_monitoring.table_results`.
- The first scan takes time.
- Cost: serverless DBUs under `DATA_QUALITY_MONITORING`, billed to the workspace.

Verified on Free Edition on 2026-12-09: the script turned it on for a scratch schema with one table, `databricks data-quality get-monitor` showed the monitor, and `--disable` removed it.

If you manage your source schema in a bundle, you can declare the monitor there instead (P9, [bundle resources](https://docs.databricks.com/aws/en/dev-tools/bundles/resources#data_quality_monitors); direct deployment engine):

```yaml
# resources:
#   data_quality_monitors:
#     source_schema_monitor:
#       object_type: schema
#       object_id: <schema UUID>
#       anomaly_detection_config: {}
```
