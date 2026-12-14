#!/usr/bin/env bash
# Write pgBackRest metrics for the node_exporter textfile collector.
# Runs as root from pgbackrest-metrics.service; pgBackRest itself runs as postgres.
set -euo pipefail

dir=/var/lib/prometheus/node-exporter
stanza=main

json="$(runuser -u postgres -- pgbackrest --stanza="$stanza" --output=json \
  --log-level-console=warn --log-level-file=off info)"

tmp="$(mktemp "$dir/.pgbackrest.prom.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

# $stanza inside the single quotes below is a jq variable, not a shell variable.
# shellcheck disable=SC2016
{
  echo "# HELP pgbackrest_backup_last_timestamp_seconds Stop time of the newest backup per type."
  echo "# TYPE pgbackrest_backup_last_timestamp_seconds gauge"
  jq -r --arg stanza "$stanza" '.[0].backup | group_by(.type)[] | max_by(.timestamp.stop)
    | "pgbackrest_backup_last_timestamp_seconds{stanza=\"\($stanza)\",type=\"\(.type)\"} \(.timestamp.stop)"' <<<"$json"
  echo "# HELP pgbackrest_stanza_status_code Status of the stanza, 0 = ok."
  echo "# TYPE pgbackrest_stanza_status_code gauge"
  jq -r --arg stanza "$stanza" '"pgbackrest_stanza_status_code{stanza=\"\($stanza)\"} \(.[0].status.code)"' <<<"$json"
  echo "# HELP pgbackrest_metrics_timestamp_seconds When this file was written."
  echo "# TYPE pgbackrest_metrics_timestamp_seconds gauge"
  echo "pgbackrest_metrics_timestamp_seconds $(date +%s)"
} > "$tmp"

chmod 644 "$tmp"
mv "$tmp" "$dir/pgbackrest.prom"
trap - EXIT
