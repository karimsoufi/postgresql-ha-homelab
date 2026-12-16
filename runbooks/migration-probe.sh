#!/bin/bash
# Probe for the migration role svc_migrate (8.2), run as root on the leader:
#   ansible pg1 -b -m ansible.builtin.script -a ../runbooks/migration-probe.sh
# Creates the table app.migrate_probe, provokes a lock timeout and an
# idle-in-transaction timeout, and drops the table again (about 90 s).
# The script module runs it in a terminal without a size (ssh -tt): psql would
# start its pager there even for a single line and wait for a key that never
# comes. Hence -P pager=off wherever the output goes to the terminal.
set -u
m() { runuser -u svc_migrate -- psql -XAt -P pager=off -d appdb "$@" 2>&1; }
optin_drop() {  # drop the probe table with the opt-in of the drop guard
  printf '%s\n' "begin;" "set local homelab.allow_drop = on;" \
    "drop table ${1:+$1 }app.migrate_probe;" "commit;" |
    runuser -u svc_migrate -- psql -XAtq -d appdb -v ON_ERROR_STOP=1 2>&1
}
optin_drop "if exists" >/dev/null   # leftover of an interrupted run

echo "1 login (session user, current user, lock_timeout, idle timeout):"
m -c "select session_user, current_user, current_setting('lock_timeout'),
      current_setting('idle_in_transaction_session_timeout')"

echo "2 create table (owner, may app_rw insert?):"
m -c "create table app.migrate_probe (id int primary key)" >/dev/null
m -c "select tableowner, has_table_privilege('app_rw', 'app.migrate_probe', 'insert')
      from pg_tables where schemaname = 'app' and tablename = 'migrate_probe'"

echo "3 alter table while another session reads it for 12 s:"
(runuser -u postgres -- psql -XAtq -d appdb \
  -c "begin; select count(*) from app.migrate_probe; select pg_sleep(12); commit;" </dev/null >/dev/null 2>&1 &)
sleep 2
start=$(date +%s)
m -c "alter table app.migrate_probe add column note text"
echo "  after $(( $(date +%s) - start )) s"
sleep 11

echo "4 open transaction left idle for 68 s:"
start=$(date +%s)
{ echo "begin;"; echo "alter table app.migrate_probe add column note text;"; sleep 68; echo "commit;"; } |
  runuser -u svc_migrate -- psql -XAtq -d appdb 2>&1 | head -n 1
echo "  after $(( $(date +%s) - start )) s, columns named note:"
m -c "select count(*) from information_schema.columns
      where table_schema = 'app' and table_name = 'migrate_probe' and column_name = 'note'"

echo "5 drop without and with opt-in:"
m -c "drop table app.migrate_probe" | head -n 1
optin_drop && echo "  dropped"
