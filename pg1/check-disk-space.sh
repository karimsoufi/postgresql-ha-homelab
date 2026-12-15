#!/usr/bin/env bash
# Warn when free space on a filesystem drops below a threshold.
# Usage: check-disk-space.sh [THRESHOLD_PERCENT] [PATH]
# Exit 0 = ok, exit 1 = below threshold.

set -euo pipefail

THRESHOLD=${1:-20}
TARGET=${2:-/}

used=$(df --output=pcent "$TARGET" | tail -1 | tr -d ' %')
free=$(( 100 - used ))

if (( free < THRESHOLD )); then
  echo "WARNING: only ${free}% free on ${TARGET} (threshold ${THRESHOLD}%)" >&2
  exit 1
fi

echo "OK: ${free}% free on ${TARGET}"
