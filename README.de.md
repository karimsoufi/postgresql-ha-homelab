# PostgreSQL-Homelab mit Hochverfügbarkeit

[English](README.md) · **Deutsch**

Zwei Cloud-Server, zuerst von Hand aufgebaut und betrieben, dann in Code gegossen: PostgreSQL 18
mit automatischem Failover (Patroni, etcd), verschlüsselte Sicherungen mit Point-in-Time-Recovery
(pgBackRest), Monitoring mit Alarmen aufs Handy (Prometheus, Grafana, Telegram), TLS mit eigener CA
und der ganze Aufbau reproduzierbar mit Ansible; ein Server wurde damit aus einem leeren System neu
aufgebaut. Acht Störungen wurden absichtlich ausgelöst, unter Zeitdruck diagnostiziert, behoben und
mit Post-Mortem und Gegenmaßnahme dokumentiert.

Das ist das Praxisprojekt einer achtwöchigen Roadmap vom Kurs zum Datenbankadministrator (Oktober
bis Dezember 2026). Das Repository enthält keine Zugangsdaten.

## Auf einen Blick

| Was | Ergebnis |
|---|---|
| Primärinstanz hart ausgeschaltet | Replik nach 23 s befördert, keine Daten verloren (RPO 0) |
| Point-in-Time-Recovery nach einem Bedienfehler | RTO 57 s, RPO 0 |
| Wiederherstellung nach Verlust des Datenverzeichnisses | RTO 4 min 4 s, RPO 15 s |
| Gelöschte Tabelle, neben der Produktion zurückgeholt | bis zur letzten bestätigten Zeile (RPO 0), Cluster durchgehend online |
| Abfrageoptimierung | 1 414,8 ms → 85,0 ms mit abdeckendem Index (Faktor 17); eine andere Abfrage Faktor 105 mit partiellem Index |
| Datenbankserver aus einem leeren System neu aufgebaut | nur mit Ansible; alle 405 wirksamen Einstellungen danach gleich |
| Störungsübungen | 8 von 8 behoben, jede mit Post-Mortem und Gegenmaßnahme |

## Was hier läuft

```mermaid
flowchart TB
    mac["Mac<br/>Ansible + Bitwarden-CLI"]
    tg["Telegram"]
    subgraph hz["Hetzner Cloud, Falkenstein · privates Netz 10.0.0.0/24"]
        subgraph n1["pg1 · 10.0.0.2"]
            db1[("PostgreSQL 18 + Patroni<br/>meist Leader")]
            repo[("pgBackRest-Repository<br/>Volume 10 GB")]
        end
        subgraph n2["pg2 · 10.0.0.3"]
            db2[("PostgreSQL 18 + Patroni<br/>meist Replik")]
            etcd["etcd"]
            mon["Prometheus · Alertmanager · Grafana"]
        end
    end
    db1 -- "Streaming-Replikation<br/>asynchron, TLS" --> db2
    db1 -- "WAL-Archiv, Sicherungen" --> repo
    db1 -. "Leader-Schlüssel<br/>TLS, Client-Zertifikat" .-> etcd
    db2 -. "Leader-Schlüssel<br/>TLS, Client-Zertifikat" .-> etcd
    mon -- "fragt Exporter ab" --> db1
    mon -- "Alarme" --> tg
    mac -- "SSH" --> hz
```

- **Server:** zwei Hetzner CX23 (x86, 40 GB) mit Ubuntu 26.04. SSH nur mit Schlüssel, Hetzner
  Cloud Firewall und ufw; Datenbankverkehr nur im privaten Netz.
- **PostgreSQL 18** aus dem PGDG-Repository. Die Anwendungsdatenbank `appdb` hat eigene Rollen für
  Anwendung, Auswertung, Monitoring und Schemaänderungen.
- **Hochverfügbarkeit:** Patroni 4.1 mit etcd 3.5 (ein Mitglied, auf pg2), asynchrone
  Streaming-Replikation mit Replikationsslots, `pg_rewind` holt einen früheren Leader zurück.
  Clusterweite Einstellungen stehen als Code in `patroni/dcs.yml`. Ein Software-Watchdog
  (softdog) startet den Leader neu, wenn dessen Patroni hängt, 5 s bevor der Leader-Schlüssel in
  etcd abläuft.
- **Sicherung:** pgBackRest 2.60 mit WAL-Archivierung von pg1. Vollsicherung sonntags,
  Differenzsicherung montags bis samstags, jeden Morgen eine Prüfung. Das Repository liegt auf
  einem eigenen Volume, komprimiert (zstd) und verschlüsselt (AES-256); zwei Vollsicherungen
  bleiben erhalten.
- **Monitoring:** node_exporter und postgres_exporter auf beiden Servern; Prometheus, Alertmanager
  und Grafana auf pg2. 24 Alarmregeln mit promtool-Tests, Zustellung per Telegram. Eine
  Anmeldeprobe prüft jede Minute, ob die Anwendungsrollen noch bis zur Passwortabfrage kommen.
- **TLS:** eine eigene Lab-CA. Clients, Replikation und `pg_rewind` verbinden sich mit
  `verify-full`. etcd nimmt Clients nur über TLS mit einem Zertifikat der Lab-CA an (Patroni und
  dba haben je ein eigenes), die REST-API von Patroni spricht HTTPS. Der CA-Schlüssel liegt
  offline in Bitwarden, Serverschlüssel verlassen ihren Server nie.
- **Automatisierung:** Ansible läuft auf dem Mac, mit einer Rolle je Baustein (21 Rollen).
  Geheimnisse liest Ansible zur Laufzeit aus Bitwarden, nie aus einer Datei.
- **Updates:** unattended-upgrades spielt jeden Tag Sicherheitsupdates ein. Pakete aus universe
  (etcd, Prometheus, Alertmanager, die Exporter) bekommen ihre über Ubuntu Pro (kostenloses
  persönliches Abo, esm-apps). etcd ist ausgenommen und wird von Hand aktualisiert, mit Patroni
  im Pausemodus, denn es hält den Leader-Schlüssel.

## Warum so

- **PostgreSQL:** Open Source, mit ausgereiften Werkzeugen für genau das, wofür ein DBA
  verantwortlich ist: Replikation, Sicherung, Monitoring.
- **pgBackRest statt nur Dumps:** Ein Dump ist eine Momentaufnahme und kann nicht nachspielen, was
  danach geschah. pgBackRest verbindet physische Sicherungen mit dem WAL-Archiv und ermöglicht so
  Point-in-Time-Recovery; es komprimiert, verschlüsselt, arbeitet parallel und prüft das
  Repository. Dumps bleiben nützlich für einzelne Objekte und Migrationen.
- **Patroni statt Umschalten von Hand:** Von Hand umzuschalten dauert Minuten und setzt voraus,
  dass jemand wach ist. Patroni überwacht beide Knoten, befördert die Replik, wenn der
  Leader-Schlüssel in etcd abläuft, und holt den früheren Leader mit `pg_rewind` zurück. Weil der
  Schlüssel in etcd liegt, kann immer nur ein Knoten Primärinstanz sein.
- **Asynchrone Replikation:** Mit nur einer Replik blockiert synchrone Replikation entweder das
  Schreiben, solange diese Replik fehlt, oder sie muss genau in diesem Moment auf asynchron
  zurückfallen. Asynchron bleibt die Primärinstanz schreibbar; der Preis: Ein Failover kann die
  letzten Transaktionen verlieren. Patroni befördert nur eine Replik mit höchstens 1 MB Rückstand
  (`maximum_lag_on_failover`), und beide Failover-Tests verloren keine Daten.
- **Ein etcd-Mitglied:** für ein Lab mit zwei Servern in Kauf genommen und unten bei den Lücken
  genannt.
- **Watchdog im Modus automatic statt required:** Ohne nutzbares Gerät läuft Patroni ungeschützt
  weiter, statt den Leader-Schlüssel abzugeben; Ansible prüft das Gerät. Den Preis zeigte die
  Übung: Auf einem Knoten, der seit dem Start von Patroni schon Leader gewesen war, übernahm
  Patroni 4.1.5 den Watchdog erst nach einem Neustart und war einmal still ohne ihn Leader.
- **Ansible mit Bitwarden statt ansible-vault:** kein Geheimnis im Repository, auch kein
  verschlüsseltes.
- **Noch kein Verbindungspooler:** Die gemessene Spitze liegt bei 5 Verbindungen je Server. Ab
  welchen Werten sich PgBouncer lohnt, ist festgehalten.

## Was gemessen wurde

| Woche | Messung | Ergebnis |
|---|---|---|
| 1 | SSH-Anmeldungen mit erfundenen Benutzernamen (vier Tage) | 4 557 vor der Cloud-Firewall, danach 0 |
| 4 | Durchschnitt je Sensor, letzte 7 Tage | 1 414,8 ms → 175,4 ms (B-Tree) → 85,0 ms (abdeckender Index), Faktor 17 |
| 4 | Die 10 neuesten Werte eines Sensors | 0,182 ms mit zusammengesetztem Index, Faktor 11 |
| 4 | Alarmwerte der letzten 30 Tage | 1,3 ms mit partiellem Index (128 kB, 850-mal kleiner als ein voller), Faktor 105 |
| 5 | Logische Sicherung von appdb (790 MB) | pg_dump 28,9 s, Datei 92 MB; Rücksicherung 33,6 s |
| 5 | Vollsicherung mit pgBackRest | 812,8 MB in 17,9 s, im Repository 248,5 MB |
| 5 | Point-in-Time-Recovery | RTO 57 s (Zeitpunkt), 51 s (Restore-Punkt), 4 min 4 s (Datenverzeichnis verloren); RPO 0 bei Bedienfehlern, 15 s beim Verlust des Datenverzeichnisses |
| 6 | Replik aufbauen mit pg_basebackup | 833 MB in 4,2 s |
| 6 | pg1 hart ausgeschaltet | rund 30 s ohne Primärinstanz (RTO = Leihfrist des Schlüssels), RPO 0 |
| 7 | Alarmregeln geprüft | 16 Regeln: 15 echt ausgelöst und entwarnt, 1 mit promtool-Test |
| 8 | Failover in Drill 3 | pg2 nach 23 s Leader, RPO 0 (62 von 62 Zeilen) |
| 8 | Client-Timeouts nach Drill 3 | eine tote Verbindung endet nach rund 10 s, statt zu hängen |
| 8 | Neustart beider Server nacheinander | jeder nach rund 20 s zurück, Switchover mit Sekunden Schreibpause |
| 8 | pg1 mit Ansible neu aufgebaut | aus einem leeren System wieder Replik (ok=113, changed=58), 405 wirksame Einstellungen gleich |
| danach | WAL des UPDATE aus Woche 5 je Kompressionsverfahren (`wal_compression`) | ohne 656 MB; lz4 362 MB in gleicher Zeit (gewählt); zstd 256 MB in doppelter Zeit; pglz 346 MB in zwölffacher Zeit |
| danach | Patroni auf dem Leader eingefroren (Watchdog-Test) | Server-Reset 25 s nach dem letzten Lebenszeichen, die Replik rund 7 s später Leader; nie zwei Primärinstanzen |

## Was schiefging: acht Störungen

Jede Störung löste ein Skript absichtlich aus, das sein eigenes Aufräumen gleich mit einplante.
Dann lief die Uhr, und die Lösung musste ohne Nachschlagen gefunden werden. Reihenfolge wie gelöst,
9. bis 14. Dezember 2026.

| # | Störung | Symptom | Ursache | Behebung und Gegenmaßnahme | Bis zur Behebung |
|---|---|---|---|---|---|
| 1 | Offene Transaktion | Webshop-Abfragen warteten 26 min; der einzige Alarm zeigte auf den Exporter | eine Migration als `postgres` hielt eine ACCESS-EXCLUSIVE-Sperre und blieb idle in transaction | Sperrhalter beendet; Timeouts für offene Transaktionen und Sperrwartezeiten, Sperren im Log, Alarm LockWaits | 26 min 09 s |
| 2 | Fehlender Index | Dashboard langsam, CPU ausgelastet, kein Alarm | abdeckender Index gelöscht; Visibility Map leer seit einem früheren VACUUM FULL | `CREATE INDEX CONCURRENTLY` und `VACUUM (ANALYZE)`: 125 ms; DDL im Log, Alarme HighCpu und SlowQueries | 16 min 52 s |
| 3 | Verbindungen erschöpft | Webshop 3 min 26 s ausgesperrt, kein Alarm | ein Dienst belegte alle Plätze für normale Rollen | `CONNECTION LIMIT` je Rolle, reservierte Plätze fürs Monitoring, Alarm ConnectionsExhausted | 5 min 02 s |
| 4 | Archivierung scheitert | Alarm nach 1 min, 11 WAL-Segmente warteten | ein Dump von Hand füllte das Backup-Volume | Dump nach Prüfung gelöscht, Archiv wieder lückenlos; Fehler von pgBackRest jetzt im Server-Log, Alarm DiskSpaceCritical | 9 min 43 s |
| 5 | Datenplatte voll | PostgreSQL stürzte ab und startete von selbst neu | ein Dienst schrieb ein Debug-Log, bis die Systemplatte voll war | Schreiber gestoppt, Datei geleert; die Reserve der Systemplatte gilt jetzt auch für die Gruppe postgres | 5 min 21 s |
| 6 | pg_hba.conf sperrt die Anwendungen aus | beide Anwendungsrollen abgewiesen, kein Alarm | eine reject-Regel aus einer Wartung in Patronis Konfiguration in etcd | Regel an der Quelle entfernt mit `patronictl edit-config`; Anmeldeprobe mit Alarm LoginGateClosed | 17 min 40 s |
| 7 | Primärinstanz hart aus | Failover nach 23 s ohne Datenverlust, aber die Anwendung hing bis zum Neustart | keine TCP-Timeouts auf den Verbindungen der Clients | Keepalives und `tcp_user_timeout` in den libpq-Diensten | 6 min 15 s |
| 8 | Tabelle versehentlich gelöscht | Fehler in der Anwendung, kein Alarm | ein Aufräumjob als `postgres` mit ungesetzter Variable löschte die Produktivtabelle | Point-in-Time-Recovery neben der Produktion; das erste Ziel war zu früh, die Wiederholung mit der Zeit des DROP brachte jede Zeile zurück; ein Event-Trigger blockiert jetzt DROP im Anwendungsschema | 7 min 59 s |

Fünf der acht Störungen lösten keinen oder einen irreführenden Alarm aus. In sechs Fällen wurde die
Gegenmaßnahme danach mit derselben Störung geprüft, in den anderen beiden mit Regeltests und Proben.

## Was noch fehlt

- **Nur ein etcd-Mitglied, auf pg2.** Fällt pg2 aus, kann pg1 den Leader-Schlüssel nicht erneuern
  und schaltet auf nur lesend. Im Echtbetrieb braucht es drei etcd-Knoten auf drei Maschinen, damit
  eine Mehrheit entscheiden kann. Dann braucht auch der Peer-Port TLS (heute HTTP, bei einem
  Mitglied ungenutzt).
- **Keine Sicherung an einem zweiten Standort.** Das Repository liegt auf einem Volume im selben
  Rechenzentrum wie die Datenbank; ein zweites Repository, zum Beispiel im Object Storage, fehlt.
- **WAL wird nur von pg1 archiviert.** Solange pg2 Leader ist, gibt es für diese Zeit kein
  Point-in-Time-Recovery.
- **Keine Lasttests** über die künstliche Last der Übungen hinaus.

## Aufbau des Repositorys

| Pfad | Inhalt |
|---|---|
| `ansible/` | `bootstrap.yml` richtet einen frischen Server als root ein, `site.yml` spielt alle Rollen ein, `inventory_check.yml` vergleicht die Dateien hier nur lesend mit den Servern; je Baustein eine Rolle unter `roles/` |
| `patroni/dcs.yml` | clusterweite Einstellungen für PostgreSQL und Patroni, die Rolle patroni spielt sie in etcd ein |
| `postgresql/` | Einstellungen je Server in `conf.d` und Debians Dateien des Clusters |
| `pgbackrest/` | `pgbackrest.conf` ohne Passphrase, systemd-Units für Sicherungen und Prüfungen, Prüfskript |
| `prometheus/` | `prometheus.yml`, Alarmregeln und ihre promtool-Tests |
| `alertmanager/` | Zustellung per Telegram und die Nachrichtenvorlage (die Chat-ID ist ein Platzhalter) |
| `grafana/` | drei Dashboards, Provisioning und die Paketquelle |
| `pg1/`, `pg2/` | Teile je Server: Messwerte zur Sicherung, Prüfung des freien Platzes, Löschschutz (pg1); Anmeldeprobe und libpq-Dienste (pg2) |
| `runbooks/` | Abläufe von Hand mit Erwartung je Schritt: Neuaufbau von pg1, Neustart beider Server, Schemaänderung, Update von etcd, TLS für etcd und Patroni |
| `scripts/` | Shell-Skripte aus Woche 2 |
| `system/`, `systemd/` | SSH-Härtung, Paketquellen, privates Netz; Drop-ins für Patroni, die Exporter, etcd und Grafana |
| `tls/homelab-ca.crt` | Zertifikat der Lab-CA (öffentlich); ihr Schlüssel liegt nicht hier |

## Benutzung

Voraussetzungen: zwei Server mit Ubuntu 26.04 in einem privaten Netz, erreichbar als `pg1` und
`pg2` über `~/.ssh/config`, Ansible mit der Collection community.general und ein Bitwarden-Tresor
mit den Einträgen, die `ansible/host_vars` nennt.

```sh
cd ansible
export BW_SESSION="$(bw unlock --raw)"
ansible-playbook bootstrap.yml --limit pg1   # fresh server, as root: base system and user dba
ansible-playbook site.yml --check --diff     # always a dry run first
ansible-playbook site.yml
```

Die Runbooks in `runbooks/` beschreiben die Abläufe von Hand, auch den kompletten Neuaufbau von
pg1 aus einem leeren System.

## Sicherheit

- Keine Passwörter, Schlüssel oder Tokens in diesem Repository. Die Passphrase von pgBackRest,
  die Datenbankpasswörter, der Bot-Token für Telegram, das Token für Ubuntu Pro und der
  CA-Schlüssel liegen in Bitwarden; Ansible schreibt geheime Dateien über stdin auf die Server,
  ohne Temp-Dateien.
- Hier stehen nur private Adressen; öffentliche IP-Adressen sind weggelassen.
- Commits laufen über eine noreply-Adresse von GitHub.

## Dokumentation

Eine ausführliche Dokumentation auf Deutsch liegt außerhalb des Repositorys: ein Betriebstagebuch
mit jedem Schritt, der Projektverlauf mit allen Messwerten und ein Heft zu den acht Störungen. Auf
Anfrage.
