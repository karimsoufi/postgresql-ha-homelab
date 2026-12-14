#!/usr/bin/env bash
# Login gate probe for the node_exporter textfile collector (measure from Drill 7).
# Tries every application role on every server without a password. The answer
# "no password supplied" means TCP, TLS (verify-full) and pg_hba.conf let the
# role reach the password step; the server logs nothing for such an attempt.
# Runs as root from login-gate-probe.service; psql itself runs as nobody.
set -euo pipefail

dir=/var/lib/prometheus/node-exporter
ca=/etc/homelab/lab-ca.crt
servers=(10.0.0.2 10.0.0.3)
roles=(svc_app svc_report)

tmp="$(mktemp "$dir/.login_gate.prom.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

{
  echo "# HELP homelab_login_gate_open 1 if the role reaches the password step on the server."
  echo "# TYPE homelab_login_gate_open gauge"
  for server in "${servers[@]}"; do
    for role in "${roles[@]}"; do
      # setpriv instead of runuser: no PAM session per attempt, so the journal stays quiet.
      # PGPASSFILE points nowhere on purpose: no password may ever be sent.
      msg="$(setpriv --reuid=nobody --regid=nogroup --clear-groups --reset-env \
        env LC_ALL=C PGPASSFILE=/nonexistent psql -w -X -At -c 'select 1' \
        "host=$server port=5432 dbname=appdb user=$role sslmode=verify-full sslrootcert=$ca connect_timeout=3" 2>&1)" || true
      case "$msg" in
        *"no password supplied"*) open=1 ;;
        *) open=0; echo "closed: $server $role: $msg" >&2 ;;
      esac
      echo "homelab_login_gate_open{server=\"$server\",role=\"$role\"} $open"
    done
  done
  echo "# HELP homelab_login_gate_timestamp_seconds When this file was written."
  echo "# TYPE homelab_login_gate_timestamp_seconds gauge"
  echo "homelab_login_gate_timestamp_seconds $(date +%s)"
} > "$tmp"

chmod 644 "$tmp"
mv "$tmp" "$dir/login_gate.prom"
trap - EXIT
