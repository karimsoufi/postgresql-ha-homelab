# Runbook: Migration in appdb

Für Änderungen am Schema app: neue Tabellen, Spalten, Indizes. Lehre aus Drill 6: Dort
lief eine Migration als postgres, ließ ihre Transaktion offen und hielt die Sperre 26
Minuten. Seit 8.2 gibt es dafür die Rolle svc_migrate, erprobt am 16.12.2026 mit
`migration-probe.sh`.

## Worauf es ankommt

- Migrationen laufen als svc_migrate, nie als postgres. Jede Sitzung arbeitet
  automatisch als app_owner: Neue Objekte gehören app_owner und bekommen dessen
  Standardrechte für app_rw und app_ro.
- Anmeldung nur auf dem Leader über den lokalen Socket, als gleichnamiger
  Systembenutzer: `sudo -u svc_migrate psql -d appdb`. Kein Passwort; über das Netz
  kommt svc_migrate nicht herein.
- `lock_timeout` 5 s: Wartet eine Anweisung länger auf eine Sperre, bricht sie ab
  (`canceling statement due to lock timeout`), statt alle anderen Abfragen hinter sich
  warten zu lassen. Dann den Sperrhalter suchen und später wiederholen.
- `idle_in_transaction_session_timeout` 1 min: Eine offene Transaktion ohne Aktivität
  endet nach einer Minute, alles darin wird zurückgerollt.
- DROP im Schema app nur mit `set local homelab.allow_drop = on` in derselben
  Transaktion (Löschschutz aus Drill 4).
- Höchstens 2 Verbindungen gleichzeitig.
- Die Werte stehen in `ansible/roles/database/defaults/main.yml`; die Rolle database
  setzt sie, nicht dieses Runbook.

## Ablauf

1. Leader finden: die Zeile mit `Leader`.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml list

2. Die Migration als Datei auf den Leader legen und dort ausführen. `-1` macht aus der
   Datei eine einzige Transaktion: alles oder nichts. Die Datei liest die Shell von
   dba, svc_migrate braucht keinen Zugriff auf das Home von dba.

       sudo -u svc_migrate psql -X -d appdb -v ON_ERROR_STOP=1 -1 < migration.sql

   `CREATE INDEX CONCURRENTLY` läuft nicht in einer Transaktion: einzeln und ohne `-1`.

3. Bei `canceling statement due to lock timeout`: den Sperrhalter ansehen, als postgres.

       sudo -u postgres psql -X -d appdb -c "select pid, usename, application_name, state, now() - xact_start as dauer, pg_blocking_pids(pid) from pg_stat_activity where datname = 'appdb'"

   Warten, bis er fertig ist, und die Migration wiederholen. Einen Sperrhalter nur
   beenden, wenn er `idle in transaction` ist und niemandem fehlt.

4. Prüfen: Die neuen Objekte gehören app_owner.

       sudo -u svc_migrate psql -X -d appdb -c '\dt app.*'

## Probe

Nach einem Neuaufbau oder einer Änderung an der Rolle, auf dem Mac im Ordner
`homelab-config/ansible`, Bitwarden entsperrt. Dauert etwa 90 s und legt die Tabelle
`app.migrate_probe` nur vorübergehend an.

    ansible pg1 -b -m ansible.builtin.script -a ../runbooks/migration-probe.sh

Erwartung: `svc_migrate|app_owner|5s|1min`, dann `app_owner|t`, der lock timeout nach
5 s, das Ende der offenen Transaktion nach 68 s mit 0 neuen Spalten, das blockierte DROP
und zuletzt `dropped`.
