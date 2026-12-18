#!/usr/bin/env bash
# Create a timestamped archive of a directory and rotate old archives.
# Usage: backup-dir.sh SOURCE_DIR DEST_DIR [RETENTION_DAYS]

set -euo pipefail
umask 077  # archives may contain secrets: files 600, dirs 700

SRC_DIR=${1:?ERROR: source directory required}
DEST_DIR=${2:?ERROR: destination directory required}
RETENTION_DAYS=${3:-7}

# --- validate before touching anything --------------------------------
if [[ ! -d "$SRC_DIR" ]]; then
  echo "ERROR: source '$SRC_DIR' is not a directory" >&2
  exit 1
fi

mkdir -p "$DEST_DIR"

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
BASE_NAME=$(basename "$SRC_DIR")
ARCHIVE="${DEST_DIR}/${BASE_NAME}-${TIMESTAMP}.tar.gz"

# A half-written archive is worse than none: it looks valid and may
# survive rotation while a complete one gets deleted.
cleanup_on_failure() {
  rm -f "$ARCHIVE"
  echo "ERROR: backup failed, incomplete archive removed: $ARCHIVE" >&2
}
trap cleanup_on_failure ERR

# --- build the archive -------------------------------------------------
tar -czf "$ARCHIVE" -C "$(dirname "$SRC_DIR")" "$BASE_NAME"
echo "created: $ARCHIVE"

# Archive is complete now. Disarm the cleanup so a later failure
# cannot delete a perfectly good backup.
trap - ERR

# --- rotate old archives, inside DEST_DIR only -------------------------
find "$DEST_DIR" -maxdepth 1 -type f -name "${BASE_NAME}-*.tar.gz" \
     -mtime +"$RETENTION_DAYS" -print -delete
