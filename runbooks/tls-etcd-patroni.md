# Runbook: TLS für etcd und die REST-API von Patroni

Seit dem 21.12.2026 spricht etcd nur TLS und nimmt nur Clients mit einem Zertifikat der
Lab-CA an; die REST-API von Patroni spricht HTTPS. Alle Zertifikate macht die Rolle tls
(`ansible/roles/tls/tasks/cert.yml`): Der Schlüssel entsteht auf dem Server und bleibt dort,
signiert wird auf dem Mac mit dem CA-Schlüssel aus Bitwarden.

## Was wo liegt

| Zertifikat | Datei (ohne .key/.crt) | Besitzer | Zweck |
|---|---|---|---|
| etcd (pg2) | `/etc/etcd/ssl/server` | etcd | serverAuth und clientAuth, für 127.0.0.1 und 10.0.0.3 |
| Patroni (je Server) | `/etc/patroni/ssl/etcd-client` | postgres | clientAuth, CN patroni-pg1 oder patroni-pg2 |
| dba (je Server) | `/home/dba/.config/patroni/etcd-client` | dba | clientAuth, CN dba-pg1 oder dba-pg2; patronictl und etcdctl |
| REST-API (je Server) | `/etc/postgresql/ssl/server` | postgres | das Serverzertifikat von PostgreSQL |
| Lab-CA | `/etc/homelab/lab-ca.crt` | root, für alle lesbar | prüft alle oben |

- Die Metriken von etcd liegen ohne TLS auf 127.0.0.1:2381. Der Peer-Port 2380 bleibt HTTP,
  solange etcd ein Mitglied hat.
- clientAuth im Zertifikat von etcd ist nötig: Das eingebaute Gateway (die HTTP-API, die
  Patroni nutzt) meldet sich mit diesem Zertifikat bei etcd selbst an.
- patronictl liest für dba `~/.config/patroni/patronictl.yaml`, auch über ssh; ein `-c` ist
  nicht nötig. `/etc/patroni/18-main.yml` ist für Patroni und Ansible (root) gedacht.

## Prüfen

Auf pg2 als dba (die Optionen für etcdctl setzt `~/.bashrc`):

    etcdctl endpoint health
    patronictl list
    curl -s -o /dev/null -w '%{http_code}\n' --cacert /etc/homelab/lab-ca.crt https://10.0.0.2:8008/health

Erwartung: `is healthy`, beide Mitglieder, `200`. Über HTTP oder ohne Client-Zertifikat
weist etcd ab (`curl` meldet `000`).

Über ssh oder ansible braucht etcdctl die Optionen ausgeschrieben:

    ansible pg2 -a 'etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/homelab/lab-ca.crt --cert=/home/dba/.config/patroni/etcd-client.crt --key=/home/dba/.config/patroni/etcd-client.key endpoint health'

## Erneuern (Frist 20.12.2028)

1. Telegram stumm schalten und Pause wie in `etcd-update.md`, Schritte 2 und 3.
2. Neu ausstellen, die Schlüssel bleiben: `ansible-playbook site.yml -e tls_issue=true`. Das
   erneuert auch die Serverzertifikate von PostgreSQL; die Rolle lädt dafür PostgreSQL und
   Patroni neu.
3. Patroni auf pg1 und pg2 unter Pause neu starten (`sudo systemctl restart
   patroni@18-main`), damit es sein neues Client-Zertifikat benutzt. etcd liest seine
   Zertifikate bei jeder Verbindung neu.
4. Pause aufheben, prüfen wie oben, Stummschaltung beenden.

## Fehlerbilder

- `CA cert does not include key usage extension`: Python ab 3.13 prüft streng (RFC 5280),
  das CA-Zertifikat braucht Key Usage. Seit dem 21.12. vorhanden (`ansible/ca_key_usage.yml`).
- `tls: bad certificate` aus dem Gateway von etcd: Dem Serverzertifikat von etcd fehlt
  clientAuth.
- `first record does not look like a TLS handshake` im Journal von etcd: Ein Client spricht
  noch Klartext, zum Beispiel Patroni mit der alten Konfiguration.
- Ansible während einer Pause: Die Rolle patroni spielt `patroni/dcs.yml` dann nicht ein
  (`edit-config --replace` würde die Pause beenden) und sagt das; nach `patronictl resume`
  noch einmal laufen lassen.

## Erprobt am 21.12.2026

Umstellung unter Pause von 17:15 bis 17:50 UTC: Lauf mit `--tags etcd`, Neustart von etcd,
vollständiger Lauf, Patroni auf beiden Servern neu gestartet. PostgreSQL lief durch, Timeline
25 und Lag 0 vorher wie nachher. Der Rückweg (alte Einstellungen von etcd, Neustart) wurde
dabei ungeplant erprobt: Patroni verband sich wieder über HTTP, die Pause blieb. Danach
Switchover zu pg2 und zurück über TLS, Timeline 27.
