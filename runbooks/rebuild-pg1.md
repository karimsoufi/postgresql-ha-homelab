# Runbook: pg1 löschen und mit Ansible neu aufbauen

Der Nachweis für 8.2: Aus einem frischen Ubuntu-Server wird nur mit `bootstrap.yml` und
`site.yml` wieder pg1, zuerst als Replica von pg2, danach wieder als Leader mit frischer
Vollsicherung. pg2 trägt den Cluster in der Zwischenzeit allein.

## Worauf es ankommt

- Das Volume mit dem pgBackRest-Repository (`/mnt/backup`) bleibt erhalten: vor dem
  Löschen aushängen und in der Console lösen, am neuen Server ohne Automount anhängen.
  Ansible hängt es per UUID ein.
- Die öffentlichen IPs bleiben (Primary IPs ohne automatisches Löschen). Dann stimmen
  `~/.ssh/config` und DNS weiter; nur known_hosts ändert sich, denn der neue Server hat
  neue Host-Schlüssel.
- Solange pg2 Leader ist, archiviert niemand WAL (pg2 hat kein `archive_mode`). Bis zur
  Vollsicherung nach dem Zurückschalten gibt es für dieses Zeitfenster kein PITR.
- pg2 trägt alles allein, ohne Ziel für einen Failover; etcd läuft ohnehin nur dort.
- postgres behält UID 100 und GID 108 (Rolle pg_host), denn das Repository auf dem Volume
  gehört 100:108.
- Debians Dateien des Clusters (`postgresql.base.conf` mit `include_dir = 'conf.d'`,
  `pg_ctl.conf`, `environment`, `pg_ident.conf`) liefert die Rolle postgresql. Patroni
  schreibt `postgresql.conf` und `pg_hba.conf` und klont die Daten von pg2. Ubuntus Patroni
  legt seine `*.backup`-Kopien neben die Konfiguration, nicht ins Datenverzeichnis; ein
  Klon bringt sie also nicht mit.
- Nicht um 02:15 (Sicherungen) und nicht um 06:15 UTC (Prüfung der Sicherungen) beginnen.

## Vorher

Auf dem Mac im Ordner `homelab-config/ansible`, Bitwarden entsperrt.

1. Ausgangslage: pg1 Leader, pg2 `streaming`, Lag 0; der Probelauf ändert nichts.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml list
       ansible-playbook site.yml --check --diff

2. Einstellungen von pg1 als Leader für den Vergleich danach festhalten (`snapshot/` ist
   nicht im Repository) und die Paketstände ansehen. Steht bei `Candidate` eine neuere
   Version als bei `Installed`, bekommt der neue pg1 die neuere; pg2 folgt danach mit
   einem eigenen Update.

       ansible pg1 -b -a "runuser -u postgres -- psql -XAt -c 'select name, setting from pg_settings order by name'" > snapshot/pg_settings_pg1_before.txt
       ansible pg1 -a 'apt-cache policy postgresql-18 patroni pgbackrest'

3. In der Hetzner Console:
   - einen Snapshot von pg1 anlegen („pg1 vor Neuaufbau"), als Rückweg; er wird in 8.4
     gelöscht;
   - bei den Primary IPs von pg1 (IPv4 und IPv6) „Automatisch löschen" ausschalten;
   - notieren: Standort, Typ, Image, Netz pg-net mit 10.0.0.2, Firewall, Labels, SSH-Key
     und den Namen des Volumes.

4. Telegram für zwei Stunden stumm schalten; die ID notieren.

       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence add --duration=120m --author=dba --comment="rebuild pg1" "alertname=~.+"'

## Abbau

5. Switchover zu pg2: pg2 Leader, pg1 `streaming`.

       ssh pg1 patronictl -c /etc/patroni/18-main.yml switchover 18-main --leader pg1 --candidate pg2 --force

6. Patroni auf pg1 stoppen und abschalten; es stoppt PostgreSQL mit. Nach etwa 30 s
   (`ttl`) zeigt die Liste nur noch pg2.

       ansible pg1 -b -m ansible.builtin.systemd_service -a 'name=patroni@18-main state=stopped enabled=false'
       ssh pg2 patronictl -c /etc/patroni/18-main.yml list

7. Das Volume aushängen und danach in der Console vom Server lösen („Detach").

       ansible pg1 -b -m ansible.posix.mount -a 'path=/mnt/backup state=unmounted'

8. In der Console den Server pg1 löschen. Primary IPs und Volume bleiben.

## Neubau

9. In der Console einen neuen Server anlegen: Name pg1, Standort, Typ und Image wie
   notiert, die beiden Primary IPs von pg1, Netz pg-net mit 10.0.0.2, SSH-Key, Firewall
   und Labels. Danach das Volume anhängen, Automount aus.

10. Auf dem Mac den alten Host-Schlüssel entfernen und den neuen annehmen. Erwartung: `pg1`
    und `enp7s0` mit 10.0.0.2.

        ssh-keygen -R "$(ssh -G pg1 | awk '/^hostname /{print $2}')"
        ssh -o StrictHostKeyChecking=accept-new -l root pg1 'hostname; ip -br addr show enp7s0'

11. Das Grundsystem als root: dba mit dem sudo-Passwort aus Bitwarden, Schlüssel, Härtung
    (sshd lädt sie sofort), Firewall, privates Netz, cloud-init aus.

        ansible-playbook bootstrap.yml --limit pg1

12. Neustart, jetzt als dba: Das prüft sudo mit dem Passwort aus Bitwarden und den Start
    ohne cloud-init. Danach kommt root nicht mehr hinein (`Permission denied`).

        ansible pg1 -b -m ansible.builtin.reboot -a 'reboot_timeout=600'
        ssh -o BatchMode=yes -l root pg1 true

13. Der Rest wie auf jedem Server. Patroni klont dabei von pg2 (rund 1,3 GB); die Rolle
    patroni wartet, bis PostgreSQL Verbindungen annimmt. Ein Fehler `Could not get lock`
    bei apt kommt von den automatischen Updates nach dem ersten Start: Lauf wiederholen.

        ansible-playbook site.yml --limit pg1 --diff

14. Prüfen: pg1 `streaming`, Lag 0; postgres hat 100:108; das Repository gehört postgres;
    conf.d hat keine Zeile ohne Wirkung (`0`).

        ssh pg2 patronictl -c /etc/patroni/18-main.yml list
        ansible pg1 -b -m shell -a "id postgres; stat -c '%U:%G %n' /mnt/backup/pgbackrest; runuser -u postgres -- psql -XAt -c \"select count(*) from pg_file_settings f join pg_settings s using (name) where f.sourcefile like '%/conf.d/%' and (s.sourcefile is distinct from f.sourcefile or s.sourceline is distinct from f.sourceline)\""

15. Probelauf über beide Server: changed=0.

        ansible-playbook site.yml --check --diff

## Zurück

16. Switchover zu pg1.

        ssh pg2 patronictl -c /etc/patroni/18-main.yml switchover 18-main --leader pg2 --candidate pg1 --force

17. Vollsicherung und Prüfung: `OK: newest backup … WAL archiving works`.

        ansible pg1 -b -a 'systemctl start pgbackrest-backup@full.service'
        ansible pg1 -b -a 'runuser -u postgres -- /usr/local/bin/check-pgbackrest.sh'

18. Vergleich mit vorher: Die Einstellungen sind gleich (Abweichungen nur bei einer neueren
    Version, siehe Schritt 2), die Probe für svc_migrate besteht.

        ansible pg1 -b -a "runuser -u postgres -- psql -XAt -c 'select name, setting from pg_settings order by name'" > snapshot/pg_settings_pg1_after.txt
        diff snapshot/pg_settings_pg1_before.txt snapshot/pg_settings_pg1_after.txt
        ansible pg1 -b -m ansible.builtin.script -a ../runbooks/migration-probe.sh

19. Die Stummschaltung aufheben, wenn nichts Unerwartetes mehr aktiv ist; TimelineChanged
    meldet noch 30 Minuten nach dem letzten Switchover.

        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 alert query --silenced'
        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence expire <ID>'

## Später (8.4)

- Den Hetzner-Snapshot des alten pg1 löschen.
- `/mnt/backup/etc-ssh` enthält die Host-Schlüssel des alten pg1 und wird nicht mehr
  gebraucht.
