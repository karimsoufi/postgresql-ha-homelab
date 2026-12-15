#!/usr/bin/env bash
# check-pgbackrest.sh: exit 1 if the stanza is not ok, the newest backup is
# too old, or WAL archiving does not work. Run as postgres.
# Usage: check-pgbackrest.sh [max_age_hours]   (default: 26)
set -euo pipefail

readonly stanza="main"
readonly max_age_hours="${1:-26}"

info_json=$(pgbackrest --stanza="$stanza" --output=json info)

status_code=$(jq -r '.[0].status.code' <<< "$info_json")
if [[ "$status_code" != "0" ]]; then
    echo "ERROR: stanza $stanza: $(jq -r '.[0].status.message' <<< "$info_json")" >&2
    exit 1
fi

newest_label=$(jq -r '.[0].backup[-1].label' <<< "$info_json")
newest_stop=$(jq -r '.[0].backup[-1].timestamp.stop' <<< "$info_json")
age_hours=$(( ($(date +%s) - newest_stop) / 3600 ))

if (( age_hours >= max_age_hours )); then
    echo "ERROR: newest backup $newest_label is $age_hours h old (limit: $max_age_hours h)" >&2
    exit 1
fi

if ! pgbackrest --stanza="$stanza" --log-level-console=warn check; then
    echo "ERROR: WAL archiving check failed for stanza $stanza" >&2
    exit 1
fi

echo "OK: newest backup $newest_label is $age_hours h old, WAL archiving works"
