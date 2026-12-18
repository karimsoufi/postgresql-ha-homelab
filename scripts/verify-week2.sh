#!/usr/bin/env bash
# Self-check for the open items of week 2. Run on pg1 as dba.
# Prints one line per check: [ OK ], [FAIL] or [INFO].
# Exit code: 0 if every check passed, 1 otherwise.

# No -e on purpose: one failing check must not stop the remaining ones.
set -uo pipefail

n_ok=0
n_fail=0
ok()   { printf '[ OK ] %s\n' "$*"; n_ok=$((n_ok + 1)); }
fail() { printf '[FAIL] %s\n' "$*"; n_fail=$((n_fail + 1)); }
info() { printf '[INFO] %s\n' "$*"; }

# check DESCRIPTION COMMAND [ARGS...] -> OK if the command succeeds.
check() {
  local desc=$1
  shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi
}

if [[ $EUID -eq 0 ]]; then
  echo "Run as dba, not as root: root reads every file, which would" >&2
  echo "make the failure test in section 1 give a false result." >&2
  exit 1
fi

# ---------------------------------------------------------------------
echo "== 1. backup-dir.sh with trap =="
script="$HOME/bin/backup-dir.sh"

if [[ ! -x "$script" ]]; then
  fail "$script exists and is executable"
elif grep -qE 'find +"?\$\{?SRC_DIR' "$script"; then
  fail "$script must never delete inside SRC_DIR - fix it first"
else
  check "cleanup trap is armed"              grep -q 'trap cleanup_on_failure ERR' "$script"
  check "cleanup trap is disarmed after tar" grep -q 'trap - ERR' "$script"

  # Throwaway source and destination: nothing outside them can be touched.
  src=$(mktemp -d)
  dst=$(mktemp -d)
  echo "data" > "$src/readable.txt"

  "$script" "$src" "$dst" >/dev/null 2>&1
  check "successful backup produces an archive" compgen -G "$dst/*.tar.gz"

  # An unreadable file makes tar fail; the half-written archive must vanish.
  rm -f "$dst"/*.tar.gz
  echo "secret" > "$src/unreadable.txt"
  chmod 000 "$src/unreadable.txt"

  if "$script" "$src" "$dst" >/dev/null 2>&1; then
    fail "backup with an unreadable file reports an error"
  else
    ok "backup with an unreadable file reports an error"
  fi
  if compgen -G "$dst/*.tar.gz" >/dev/null; then
    fail "failed backup removes its incomplete archive"
  else
    ok "failed backup removes its incomplete archive"
  fi

  chmod 600 "$src/unreadable.txt"
  rm -rf "$src" "$dst"
fi

# ---------------------------------------------------------------------
echo "== 2. tmux =="
if command -v tmux >/dev/null; then
  ok "tmux is installed ($(tmux -V))"
  info "open tmux sessions: $(tmux ls 2>/dev/null | wc -l)"
else
  fail "tmux is installed"
fi
info "detaching with Ctrl+b, then d, has to be tested by hand"

# ---------------------------------------------------------------------
echo "== 3. SSH attack statistics =="
if id -nG | grep -qw adm; then
  ok "$(whoami) is in group adm (can read the journal)"
else
  fail "$(whoami) is in group adm (can read the journal)"
fi

oldest=$(journalctl -u ssh -q --no-pager -o short-iso 2>/dev/null | head -1 | cut -c1-10)
attempts=$(journalctl -u ssh -q --no-pager 2>/dev/null | grep -c 'Invalid user')
last=$(journalctl -u ssh -q --no-pager -o short-iso 2>/dev/null \
       | grep 'Invalid user' | tail -1 | cut -c1-19)

info "oldest ssh entry in the journal: ${oldest:-none}"
info "invalid-user attempts in total:  $attempts"
info "last invalid-user attempt:       ${last:-none}"
info "top 5 sources, last octet masked:"
journalctl -u ssh -q --no-pager 2>/dev/null \
  | grep 'Invalid user' \
  | grep -oE 'from [0-9.]+' | awk '{print $2}' \
  | sed -E 's/\.[0-9]+$/.x/' \
  | sort | uniq -c | sort -rn | head -5

# ---------------------------------------------------------------------
echo "== 4. systemd timer disk-check (section 2.2) =="
check "check-disk-space.sh is installed in /usr/local/bin" \
      test -x /usr/local/bin/check-disk-space.sh

if systemctl cat disk-check.timer >/dev/null 2>&1; then
  ok "disk-check.timer exists"
  check "timer is enabled (survives a reboot)" systemctl is-enabled -q disk-check.timer
  check "timer is active"                      systemctl is-active -q disk-check.timer
  if systemctl cat disk-check.service 2>/dev/null | grep -q 'check-disk-space.sh 99'; then
    fail "no leftover test override (run: sudo systemctl revert disk-check.service)"
  else
    ok "no leftover test override"
  fi
  last_run=$(journalctl -u disk-check.service -q --no-pager -n 1 -o cat 2>/dev/null)
  info "last run said: ${last_run:-nothing yet}"
else
  fail "disk-check.timer exists (section 2.2 still open)"
fi

# ---------------------------------------------------------------------
echo "== 5. general health =="
failed_units=$(systemctl list-units --failed --no-legend 2>/dev/null | wc -l)
if [[ $failed_units -eq 0 ]]; then
  ok "no failed systemd units"
else
  fail "no failed systemd units ($failed_units found: systemctl list-units --failed)"
fi
if [[ -f /var/run/reboot-required ]]; then
  info "a reboot is pending after updates"
fi

echo
echo "Summary: $n_ok ok, $n_fail failed"
exit $(( n_fail > 0 ))
