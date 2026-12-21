# Runbook: etcd auf pg2 aktualisieren

etcd hält den Leader-Schlüssel von Patroni und läuft als einziges Mitglied auf pg2.
Updates von etcd-server und etcd-client kommen deshalb nicht über unattended-upgrades
(`/etc/apt/apt.conf.d/52homelab-etcd-by-hand`, gesetzt von der Rolle ubuntu_pro),
sondern von Hand, mit Patroni im Pausemodus. Die Sicherheitsupdates für etcd liefert
Ubuntu Pro (esm-apps).

## Worauf es ankommt

- Fehlt etcd länger, als Patroni wartet, stuft Patroni den Leader herunter, und pg1
  nimmt nur noch Lesezugriffe an. Im Pausemodus (`patronictl pause`) tut Patroni das
  nicht.
- Beim Update startet dpkg etcd neu; das dauert Sekunden. PostgreSQL läuft weiter.
- etcd spricht seit dem 21.12. nur TLS und will ein Client-Zertifikat der Lab-CA. Über ssh
  oder ansible braucht etcdctl deshalb die Optionen unten; in einer Shell von dba auf pg2
  setzt `~/.bashrc` sie. patronictl findet seine Einstellungen für dba in
  `~/.config/patroni/patronictl.yaml`, auch über ssh.
- Nicht um 02:15 (Sicherungen) und nicht um 06:15 (Prüfung der Sicherungen) starten.

## Ablauf

Auf dem Mac im Ordner `homelab-config/ansible`, Bitwarden entsperrt.

1. Was steht an: etcd-server und etcd-client mit neuer Version; pg1 Leader, pg2
   `streaming`.

       ansible pg2 -a 'apt list --upgradable'
       ssh pg1 patronictl list

2. Telegram für die Wartung stumm schalten; die ID für später notieren.

       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence add --duration=30m --author=dba --comment="etcd update" "alertname=~.+"'

3. Pause: `Success: cluster management is paused`.

       ssh pg1 patronictl pause --wait

4. Aktualisieren. Danach meldet etcd `is healthy` und die neue Version.

       ansible pg2 -b -m ansible.builtin.apt -a 'name=etcd-server,etcd-client state=latest only_upgrade=true update_cache=true'
       ansible pg2 -a 'etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/homelab/lab-ca.crt --cert=/home/dba/.config/patroni/etcd-client.crt --key=/home/dba/.config/patroni/etcd-client.key endpoint health'
       ansible pg2 -a 'etcdctl version'

5. Pause aufheben: pg1 Leader, pg2 `streaming`, Timeline unverändert.

       ssh pg1 patronictl resume --wait
       ssh pg1 patronictl list

6. Nachweis: etcd steht nicht mehr unter den offenen Updates.

       ansible pg2 -a 'pro security-status --esm-apps'

7. Stummschaltung beenden, wenn nichts mehr aktiv ist.

       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 alert query --silenced'
       ssh pg2 'amtool --alertmanager.url=http://127.0.0.1:9093 silence expire <ID>'

## Erprobt am 21.12.2026

etcd-server und etcd-client von 3.5.16-10 auf 3.5.16-10ubuntu0.26.04.1~esm1 (esm-apps).
Unter Pause neu gestartet (ActiveEnterTimestamp 11:08:55 UTC), danach `is healthy` in
3,5 ms. pg1 blieb Leader, pg2 streamte weiter, Timeline 25 und Lag 0 vorher wie nachher;
kein Alarm.
