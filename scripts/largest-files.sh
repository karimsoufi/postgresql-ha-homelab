#!/usr/bin/env bash
set -euo pipefail

PFAD=${1:-/var}
ANZAHL=${2:-10}

if [[ ! -d "$PFAD" ]]; then
  echo "FEHLER: '$PFAD' ist kein Verzeichnis" >&2
  exit 1
fi

# head schliesst die Pipe frueh -> SIGPIPE bei sort.
# pipefail hier gezielt aussetzen.
set +o pipefail
find "$PFAD" -type f -printf '%s %p\n' 2>/dev/null \
  | sort -rn \
  | head -n "$ANZAHL"
set -o pipefail
