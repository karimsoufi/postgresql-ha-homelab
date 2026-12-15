# Runbook: beide Server nacheinander neu starten

Für Einstellungen, die einen Neustart von PostgreSQL brauchen (`Pending restart` in
`patronictl list --extended`), und für Updates, die needrestart nicht selbst neu startet.
Erprobt am 15.12.2026 (8.2) mit `pg_stat_statements` und `reserved_connections`.

## Worauf es ankommt

- Auf pg2 läuft etcd. Fehlt etcd, stuft Patroni den Leader herunter, und pg1 nimmt nur
  noch Lesezugriffe an. Im Pausemodus (`patronictl pause`) tut Patroni das nicht. pg2
  startet deshalb nur unter Pause neu und nur, solange es Replica ist.
- Im Pausemodus stoppt Patroni PostgreSQL beim Herunterfahren nicht und startet es danach
  auch nicht. Vor dem Neustart PostgreSQL selbst stoppen, danach `resume`.
- pg1 startet als Replica neu: Switchover zu pg2, Neustart, Switchover zurück.
- pg2 archiviert kein WAL. Nach dem Zurückschalten folgt eine Differenzsicherung, ab der
  wieder alles wiederherstellbar ist.
- `patronictl list` zeigt neue Zustände erst nach bis zu 10 s (`loop_wait`).
- Nicht um 02:15 (Sicherungen) und nicht um 06:15 (Prüfung der Sicherungen) starten.

## Ablauf

Auf dem Mac im Ordner `homelab-config/ansible`, Bitwarden entsperrt.

1. Ausgangslage: pg1 Leader, pg2 `streaming`, Lag 0.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml list --extended

2. Telegram für die Wartung stumm schalten; die ID für später notieren.

       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence add --duration=60m --author=dba --comment="rolling restart" "alertname=~.+"'

3. Pause: `Success: cluster management is paused`.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml pause --wait

4. PostgreSQL auf pg2 sauber stoppen: `server stopped`.

       ansible pg2 -b -a 'runuser -u postgres -- /usr/lib/postgresql/18/bin/pg_ctl stop -D /var/lib/postgresql/18/main -m fast'

5. pg2 neu starten. Danach laufen etcd und Patroni, pg1 ist weiter Leader, pg2 `stopped`.

       ansible pg2 -b -m ansible.builtin.reboot -a 'reboot_timeout=600'
       ansible pg2 -a 'systemctl is-active etcd patroni@18-main'

6. Pause aufheben. Patroni startet PostgreSQL auf pg2, nach etwa 20 s streamt pg2.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml resume --wait

7. Switchover zu pg2. Patroni startet PostgreSQL auf pg1 dabei neu.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml switchover 18-main --leader pg1 --candidate pg2 --force

8. pg1 als Replica neu starten. Patroni stoppt und startet PostgreSQL selbst.

       ansible pg1 -b -m ansible.builtin.reboot -a 'reboot_timeout=600'

9. Switchover zurück zu pg1.

       ssh pg2 patronictl -c /etc/patroni/18-main.yml switchover 18-main --leader pg2 --candidate pg1 --force

10. Differenzsicherung und Prüfung: `OK: newest backup … WAL archiving works`.

        ansible pg1 -b -a 'systemctl start pgbackrest-backup@diff.service'
        ansible pg1 -b -a 'runuser -u postgres -- /usr/local/bin/check-pgbackrest.sh'

11. `ansible-playbook site.yml --check --diff` zeigt, ob nach dem Neustart noch etwas
    fehlt, zum Beispiel eine Erweiterung, die erst mit der geladenen Bibliothek geht.

12. Die Stummschaltung auslaufen lassen: TimelineChanged meldet noch 30 Minuten nach dem
    letzten Switchover. Wer sie früher beenden will, prüft erst, was noch aktiv ist.

        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 alert query --silenced'
        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence expire <ID>'

## Gemessen am 15.12.2026

| Schritt | Ergebnis |
|---|---|
| Neustart pg2 unter Pause | 22 s; pg1 blieb Leader auf Timeline 21 und schreibbar |
| Switchover zu pg2 | 16:38:51 UTC, Timeline 22 |
| Neustart pg1 als Replica | 21 s |
| Switchover zurück zu pg1 | 16:43:40 UTC, Timeline 23; pg2 war 4 min 49 s Leader |
| Differenzsicherung | 20261215-164445D, eine Minute nach dem Zurückschalten |
