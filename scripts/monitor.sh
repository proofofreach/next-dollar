#!/usr/bin/env bash
# Monitoring on or off with one command: the three SQL alerts and the daily build (06:00 UTC, one hour before the
# alerts). It saves alert_pause_status and build_pause_status in .databricks/bundle/<target>/variable-overrides.json,
# so a later scripts/install.sh keeps the choice, and deploys. It runs no build.
# Each alert sends email to the installing user. A daily build uses warehouse time every day (docs/monitoring.md).
# Usage: scripts/monitor.sh on|off [target, default demo]
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:?usage: scripts/monitor.sh on|off [target]}"; T="${2:-demo}"
case "$MODE" in on) S=UNPAUSED ;; off) S=PAUSED ;; *) echo "usage: scripts/monitor.sh on|off [target]" >&2; exit 1 ;; esac
OVR=".databricks/bundle/$T/variable-overrides.json"
[[ -f "$OVR" ]] || { echo "monitor: $OVR not found. Run scripts/install.sh $T first." >&2; exit 1; }
# The saved warehouse wins over the lookup in databricks.yml only as an environment variable (docs/configuration.md).
W=$(jq -r '.warehouse_id // empty' "$OVR"); [[ -n "$W" ]] && export BUNDLE_VAR_warehouse_id="$W"
jq --arg s "$S" '. + {alert_pause_status: $s, build_pause_status: $s}' "$OVR" > "$OVR.tmp" && mv "$OVR.tmp" "$OVR"
scripts/generate.sh "$T" >/dev/null
databricks bundle deploy -t "$T" >/dev/null
SUM=$(databricks bundle summary -t "$T" -o json)
echo "Monitoring $MODE for target $T: alerts and daily build $S."
jq -r '.resources.alerts | to_entries[] | "Alert \(.key): \(.value.url)"' <<<"$SUM"
if [[ $S == UNPAUSED ]]; then
  NEXT=$(python3 -c "import datetime as d; n = d.datetime.now(d.timezone.utc); t = n.replace(hour=6, minute=0, second=0, microsecond=0); print((t if t > n else t + d.timedelta(days=1)).strftime('%Y-%m-%d %H:%M UTC'))")
  echo "Next build: $NEXT. The alerts run one hour later and email $(databricks current-user me -o json | jq -r .userName)."
fi
