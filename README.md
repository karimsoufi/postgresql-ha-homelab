# homelab-config

Konfiguration des Homelabs als Dateien. Hier liegen nie Zugangsdaten.
In Woche 8 wird daraus ein Git-Repository.

alertmanager/            Zustellung per Telegram: alertmanager.yml und die
                         Nachrichtenvorlage homelab.tmpl (auf pg2 unter
                         /etc/prometheus/). CHAT_ID ist ein Platzhalter: beim
                         Einsetzen durch die Nummer aus ~/telegram_chat_id auf
                         pg2 ersetzen
grafana/dashboards/      drei Dashboards: Überblick, Datenbank, Betriebssystem
grafana/provisioning/    sagt Grafana, wo die Dashboards liegen (auf pg2 unter
                         /etc/grafana/provisioning/dashboards/homelab.yml)
prometheus/rules/        Alarmregeln (auf pg2 unter /etc/prometheus/rules/)
prometheus/tests/        Tests für die Alarmregeln, auch für Alarme, die man nicht
                         gefahrlos auslösen kann
                         (promtool test rules homelab_test.yml)
pg1/                     Messwerte zur Sicherung für node_exporter (Skript, Service,
                         Timer; auf pg1 unter /usr/local/bin und /etc/systemd/system)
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
                         gegen tote Verbindungen (Drill 3)
ansible/                 Ansible auf dem Mac (8.2): ansible.cfg und Inventar mit den
                         SSH-Namen pg1 und pg2. Geheimnisse holt Ansible zur Laufzeit
                         aus Bitwarden (bw), nie aus einer Datei; host_vars nennen nur
                         die Namen der Einträge. inventory_check.yml vergleicht nur
                         lesend die Dateien hier mit den Servern; site.yml spielt
                         sie mit Rollen ein (zuerst immer --check --diff);
                         snapshot_base.yml liest das Grundsystem nach
                         ansible/snapshot/ (maskiert, nicht im Repository)
system/                  Grundsystem für Ansible (8.2): SSH-Härtung, öffentlicher
                         Schlüssel von dba, automatische Updates, PGDG-Quelle,
                         needrestart-Ausnahme für Patroni
.gitignore               hält Schlüssel, Vault-Dateien und lokalen Kram aus Git heraus
