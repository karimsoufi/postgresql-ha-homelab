# homelab-config

Konfiguration des Homelabs als Dateien. Hier liegen nie Zugangsdaten.
In Woche 8 wird daraus ein Git-Repository.

alertmanager/            Zustellung per Telegram: alertmanager.yml und die
                         Nachrichtenvorlage homelab.tmpl (auf pg2 unter
                         /etc/prometheus/). CHAT_ID ist ein Platzhalter: beim
                         Einsetzen durch die Nummer aus ~/telegram_chat_id auf
                         pg2 ersetzen. Dazu die Argumente des Dienstes
                         (prometheus-alertmanager.default, /etc/default/)
grafana/apt/             Paketquelle und Signaturschlüssel von Grafana (pg2)
grafana/dashboards/      drei Dashboards: Überblick, Datenbank, Betriebssystem
grafana/provisioning/    sagt Grafana, wo die Dashboards liegen (auf pg2 unter
                         /etc/grafana/provisioning/dashboards/homelab.yml), und
                         die Datenquelle Prometheus (prometheus-datasource.yml)
patroni/dcs.yml          DCS-Konfiguration des Clusters 18-main, die Quelle für
                         etcd: Die Rolle patroni zeigt den Unterschied im
                         Probelauf und spielt ihn mit patronictl edit-config
                         --replace ein. Einstellungen mit Neustart stehen danach
                         auf pending restart; Ansible startet nichts neu
postgresql/              start.conf (manual: Patroni startet PostgreSQL) und je
                         Server die Einstellungen in conf.d, gleich aufgebaut: nur,
                         was Patroni nicht selbst setzt; pg1 zusätzlich mit Archiv.
                         Dazu Debians Dateien des Clusters, wie pg_createcluster sie
                         schrieb (postgresql.base.conf mit include_dir 'conf.d',
                         pg_ctl.conf, environment, pg_ident.conf)
pgbackrest/              pgBackRest auf pg1: pgbackrest.conf ohne Passphrase, Units
                         für Sicherungen und Prüfung, Prüfskript
prometheus/              prometheus.yml (Ziele über das private Netz) und die
                         Argumente (prometheus.default, /etc/default/prometheus)
prometheus/rules/        Alarmregeln (auf pg2 unter /etc/prometheus/rules/)
prometheus/tests/        Tests für die Alarmregeln, auch für Alarme, die man nicht
                         gefahrlos auslösen kann
                         (promtool test rules homelab_test.yml)
pg1/                     Messwerte zur Sicherung für node_exporter (Skript, Service,
                         Timer; auf pg1 unter /usr/local/bin und /etc/systemd/system)
                         und die Prüfung des freien Platzes aus Woche 2 (disk-check)
pg1/app_drop_guard.sql   Löschschutz für appdb (Drill 4): Event-Trigger, der jedes
                         DROP im Schema app zurückrollt, auch für postgres; gewollt
                         nur mit set local homelab.allow_drop = on. Einspielen auf
                         dem Leader mit psql -f, die Replik folgt
pg2/                     Anmeldeprobe für node_exporter (Skript, Service, Timer;
                         auf pg2 unter /usr/local/bin und /etc/systemd/system):
                         kommen svc_app und svc_report ohne Passwort bis zur
                         Passwortabfrage? Braucht die Lab-CA in /etc/homelab
pg2/pg_service.conf      libpq-Dienste appdb-rw und appdb-ro für dba auf pg2
                         (~/.pg_service.conf, ohne Passwörter), mit Timeouts
                         gegen tote Verbindungen (Drill 3). Für verify-full legt
                         die Rolle dba_pg_service die Lab-CA als
                         ~/.postgresql/root.crt dazu
ansible/                 Ansible auf dem Mac (8.2): ansible.cfg und Inventar mit den
                         SSH-Namen pg1 und pg2. Geheimnisse holt Ansible zur Laufzeit
                         aus Bitwarden (bw), nie aus einer Datei; host_vars nennen nur
                         die Namen der Einträge. Pipelining gilt auch lokal: Modul-
                         Argumente (auch Geheimnisse) landen in keiner Temp-Datei.
                         inventory_check.yml vergleicht nur lesend die Dateien
                         hier mit den Servern; site.yml spielt sie mit Rollen ein
                         (zuerst immer --check --diff); bootstrap.yml richtet einen
                         frischen Server als root ein (Grundsystem, dba mit dem
                         sudo-Passwort aus Bitwarden), danach läuft site.yml als
                         dba; snapshot_base.yml und
                         snapshot_pg.yml lesen Grundsystem und PostgreSQL-Stack
                         nach ansible/snapshot/ (Geheimnisse geschwärzt, Adressen
                         maskiert, nicht im Repository); ca_to_bitwarden.yml legt
                         den Schlüssel der Lab-CA einmalig als sichere Notiz in
                         Bitwarden an, ca_offline.yml prüft die Kopie mit einer
                         Probesignatur und löscht danach (nur nach Eingabe von
                         DELETE) die privaten Schlüssel auf pg1. Neue
                         Serverzertifikate stellt die Rolle tls aus: Schlüssel
                         auf dem Server, Signatur auf dem Mac mit dem CA-Schlüssel
                         aus Bitwarden (-e tls_issue=true erzwingt ein neues).
                         Geheime Dateien auf den Servern (.pgpass,
                         cipher.conf, Bot-Token) schreibt die Rolle secret_file
                         über stdin, ohne Diff und ohne Temp-Datei auf dem Mac.
                         Die Rolle database legt Rechte, Erweiterungen und die
                         Migrationsrolle svc_migrate in PostgreSQL an, nur auf dem
                         Primary; pg_host legt den gleichnamigen Systembenutzer an
                         (Anmeldung per peer, ohne Passwort). backup_volume meldet
                         bei jedem Lauf, was auf /mnt/backup außer dem Repository
                         liegt (Drill 2)
runbooks/                Abläufe von Hand mit Erwartung je Schritt:
                         rolling-restart.md startet beide Server nacheinander neu
                         (Pause, Switchover, Differenzsicherung), erprobt 15.12.;
                         migration.md ändert das Schema app als svc_migrate,
                         migration-probe.sh prüft die Rolle (Timeouts, Eigentümer);
                         rebuild-pg1.md setzt pg1 frisch auf (Rebuild) und baut ihn
                         mit Ansible neu auf
scripts/                 Shell-Skripte aus Woche 2, am 18.12. aus dem Snapshot des
                         alten pg1 gerettet: largest-files.sh (größte Dateien unter
                         einem Pfad), backup-dir.sh (Archiv mit Zeitstempel und
                         Rotation, ein trap entfernt halbe Archive), verify-week2.sh
                         (Selbsttest der Punkte aus Woche 2, erwartet backup-dir.sh in
                         ~/bin). Auf dem neuen pg1 nicht installiert
system/                  Grundsystem für Ansible (8.2): SSH-Härtung, öffentlicher
                         Schlüssel von dba, automatische Updates, PGDG-Quelle,
                         needrestart-Ausnahme für Patroni, privates Netz (netplan)
systemd/                 Drop-ins für Patroni, die Exporter, etcd und Grafana
tls/homelab-ca.crt       Zertifikat der Lab-CA (öffentlich); der Schlüssel liegt nur
                         in Bitwarden, Serverschlüssel bleiben auf ihrem Server
.gitignore               hält Schlüssel, Vault-Dateien und lokalen Kram aus Git heraus
