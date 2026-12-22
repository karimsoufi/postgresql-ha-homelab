# Runbook: pg1 frisch aufsetzen und mit Ansible neu aufbauen

Der Nachweis für 8.2: Aus einem frischen Ubuntu-Server wird nur mit `bootstrap.yml` und
`site.yml` wieder pg1, zuerst als Replica von pg2, danach wieder als Leader mit frischer
Vollsicherung. pg2 trägt den Cluster in der Zwischenzeit allein.

## Worauf es ankommt

- pg1 wird mit Rebuild neu aufgesetzt, nicht gelöscht: Am 17.12. war CX23
  (Cost-Optimized) in Falkenstein nicht wählbar, und Primary IPs und Volume sind an den
  Standort gebunden. Rebuild überschreibt die ganze Platte mit dem frischen Image; Typ,
  öffentliche IPs, privates Netz mit 10.0.0.2, Firewall und Labels bleiben am Server.
  Den SSH-Key vom Anlegen spielt Hetzner beim ersten Start per cloud-init wieder ein.
  Einen geschützten Server setzt Hetzner nicht neu auf.
- Das Volume mit dem pgBackRest-Repository (`/mnt/backup`) bleibt erhalten: vorher
  aushängen und in der Console lösen, danach ohne Automount wieder anhängen. Ansible
  hängt es per UUID ein.
- `~/.ssh/config` und DNS stimmen weiter; nur known_hosts ändert sich, denn das frische
  System hat neue Host-Schlüssel.
- Den Snapshot als Rückweg gibt es erst vom ausgeschalteten pg1: Bei einem laufenden
  Server garantiert Hetzner keine konsistenten Daten. Volumes sind nie in einem Snapshot.
- Solange pg2 Leader ist, archiviert niemand WAL (pg2 hat kein `archive_mode`). Bis zur
  Vollsicherung nach dem Zurückschalten gibt es für dieses Zeitfenster kein PITR.
- pg2 trägt alles allein, ohne Ziel für einen Failover; etcd läuft ohnehin nur dort.
- postgres bekommt die Nummern, die das Image frei lässt: Am 17.12. hatte im neueren Image
  pollinate die UID 100. Das Repository auf dem Volume übergibt die Rolle backup_volume
  per Name an postgres.
- Debians Dateien des Clusters (`postgresql.base.conf` mit `include_dir = 'conf.d'`,
  `pg_ctl.conf`, `environment`, `pg_ident.conf`) liefert die Rolle postgresql. Patroni
  schreibt `postgresql.conf` und `pg_hba.conf` und klont die Daten von pg2. Ubuntus Patroni
  legt seine `*.backup`-Kopien neben die Konfiguration, nicht ins Datenverzeichnis; ein
  Klon bringt sie also nicht mit.
- Nicht um 02:15 (Sicherungen) und nicht um 06:15 UTC (Prüfung der Sicherungen) beginnen.

## Vorher

Auf dem Mac im Ordner `homelab-config/ansible`, Bitwarden entsperrt.

1. Ausgangslage: pg1 Leader, pg2 `streaming`, Lag 0; der Probelauf ändert nichts.

       ssh pg1 patronictl list
       ansible-playbook site.yml --check --diff

2. Einstellungen und Paketliste von pg1 als Leader für den Vergleich danach festhalten
   (`snapshot/` ist nicht im Repository) und die Paketstände ansehen. Steht bei
   `Candidate` eine neuere Version als bei `Installed`, bekommt der neue pg1 die neuere;
   pg2 folgt danach mit einem eigenen Update.

       ansible pg1 -b -a "runuser -u postgres -- psql -XAt -c 'select name, setting from pg_settings order by name'" > snapshot/pg_settings_pg1_before.txt
       ansible pg1 -a 'dpkg --get-selections' > snapshot/packages_pg1_before.txt
       ansible pg1 -a 'apt-cache policy postgresql-18 patroni pgbackrest'

3. In der Hetzner Console bei den Primary IPs von pg1 (IPv4 und IPv6) das automatische
   Löschen ausschalten; das Papierkorb-Symbol verschwindet. Für den Rebuild nicht nötig,
   aber so bleiben die IPs, falls pg1 doch einmal gelöscht wird.

4. Telegram für drei Stunden stumm schalten; die ID notieren.

       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence add --duration=180m --author=dba --comment="rebuild pg1" "alertname=~.+"'

## Abbau

5. Switchover zu pg2: pg2 Leader, pg1 `streaming`.

       ssh pg1 patronictl switchover 18-main --leader pg1 --candidate pg2 --force

6. Patroni auf pg1 stoppen und abschalten; es stoppt PostgreSQL mit. Erwartung:
   `disabled` und `inactive`; nach etwa 30 s (`ttl`) zeigt die Liste nur noch pg2.

       ansible pg1 -b -m ansible.builtin.shell -a 'systemctl disable --now patroni@18-main; systemctl is-enabled patroni@18-main; systemctl is-active patroni@18-main; true'
       ssh pg2 patronictl list

7. Das Volume aushängen und pg1 in einer Minute herunterfahren lassen (sauber, nicht
   hart ausschalten).

       ansible pg1 -b -m ansible.posix.mount -a 'path=/mnt/backup state=unmounted'
       ansible pg1 -b -a 'shutdown -h +1'

8. In der Console, sobald pg1 aus ist: den Snapshot „pg1 vor Neuaufbau" anlegen
   (Rückweg, wird in 8.4 gelöscht) und warten, bis er fertig ist. Dann das Volume lösen
   und pg1 mit Rebuild neu aufsetzen, Image Ubuntu 26.04. Die alte Platte ist damit weg;
   pg1 startet mit dem frischen System.

## Neubau

9. In der Console das Volume wieder an pg1 hängen, Automount aus. Im Reiter Netzwerk
   steht weiter pg-net mit 10.0.0.2.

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

14. Prüfen: pg1 `streaming`, Lag 0; das Repository gehört `postgres:postgres`; conf.d hat
    keine Zeile ohne Wirkung (`0`).

        ssh pg2 patronictl list
        ansible pg1 -b -m shell -a "id postgres; stat -c '%U:%G %n' /mnt/backup/pgbackrest; runuser -u postgres -- psql -XAt -c \"select count(*) from pg_file_settings f join pg_settings s using (name) where f.sourcefile like '%/conf.d/%' and (s.sourcefile is distinct from f.sourcefile or s.sourceline is distinct from f.sourceline)\""

15. Probelauf über beide Server: changed=0.

        ansible-playbook site.yml --check --diff

## Zurück

16. Switchover zu pg1.

        ssh pg2 patronictl switchover 18-main --leader pg2 --candidate pg1 --force

17. Vollsicherung und Prüfung: `OK: newest backup … WAL archiving works`.

        ansible pg1 -b -a 'systemctl start pgbackrest-backup@full.service'
        ansible pg1 -b -a 'runuser -u postgres -- /usr/local/bin/check-pgbackrest.sh'

18. Vergleich mit vorher: Die Einstellungen sind gleich (Abweichungen nur bei einer neueren
    Version, siehe Schritt 2), die Probe für svc_migrate besteht. Die Paketliste ist gleich,
    bis auf Kernel des alten Systems. Ein zusätzliches Paket kommt meist über Empfehlungen
    von apt; so kamen beim Neuaufbau am 17.12. ipmitool und openipmi auf pg1 (gefunden 22.12.).

        ansible pg1 -b -a "runuser -u postgres -- psql -XAt -c 'select name, setting from pg_settings order by name'" > snapshot/pg_settings_pg1_after.txt
        diff snapshot/pg_settings_pg1_before.txt snapshot/pg_settings_pg1_after.txt
        ansible pg1 -a 'dpkg --get-selections' > snapshot/packages_pg1_after.txt
        diff snapshot/packages_pg1_before.txt snapshot/packages_pg1_after.txt
        ansible pg1 -b -m ansible.builtin.script -a ../runbooks/migration-probe.sh

19. Die Stummschaltung aufheben, wenn nichts Unerwartetes mehr aktiv ist; TimelineChanged
    meldet noch 30 Minuten nach dem letzten Switchover.

        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 alert query --silenced'
        ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence expire <ID>'

## Variante: löschen und neu anlegen

Ist der Typ von pg1 an seinem Standort zu haben, lässt sich der Server auch ganz löschen.
Dann gilt zusätzlich:

- Primary IPs und Volume sind an den Standort gebunden: Der neue Server entsteht am
  selben. Vorher im Dialog zum Anlegen prüfen, ob der Typ wählbar ist. Den Schutz der
  Primary IPs nicht einschalten, er verhindert das Löschen des Servers.
- In Schritt 8 den Server löschen statt Rebuild. In Schritt 9 einen neuen Server anlegen:
  Name pg1, Standort, Typ und Image wie vorher, die beiden Primary IPs, Netz pg-net,
  SSH-Key, Firewall und Labels, dann das Volume ohne Automount anhängen. Die private
  Adresse vergibt Hetzner selbst; Schritt 10 prüft, dass es 10.0.0.2 ist.

## Danach

- Den Snapshot erst löschen, wenn nichts mehr darin fehlt. Was Ansible nicht kennt,
  liegt vor allem im Home von dba. Prüfen mit einem temporären Server aus dem
  Snapshot: ohne privates Netz, mit Firewall, im Rescue-System (linux64) `/dev/sda1`
  nur lesend einhängen (`mount -o ro /dev/sda1 /mnt`), mit dem Repository vergleichen
  und Fehlendes mit `scp -p` holen. Danach temporären Server und Snapshot löschen.
  Am 18.12. fehlten so drei Skripte aus Woche 2, jetzt in `scripts/`.
- Ebenfalls am 18.12. gelöscht: `/mnt/backup/etc-ssh` mit den Host-Schlüsseln des
  alten pg1 aus Woche 2.
