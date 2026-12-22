# PostgreSQL high-availability homelab

**English** · [Deutsch](README.de.md)

Two cloud servers, first set up and operated by hand, then turned into code: PostgreSQL 18 with
automatic failover (Patroni, etcd), encrypted backups with point-in-time recovery (pgBackRest),
monitoring with alerts to the phone (Prometheus, Grafana, Telegram), TLS with a private CA, and the
whole stack reproducible with Ansible; one server was rebuilt from an empty system with it. Eight incidents were caused on purpose, diagnosed under time
pressure, fixed, and written up with a post-mortem and a countermeasure.

This is the practical project of an eight-week roadmap from course to database administrator
(October to December 2026). The repository contains no credentials.

## At a glance

| What | Result |
|---|---|
| Primary powered off hard | replica promoted after 23 s, no data lost (RPO 0) |
| Point-in-time recovery after an operator error | RTO 57 s, RPO 0 |
| Recovery after losing the data directory | RTO 4 min 4 s, RPO 15 s |
| Dropped table, restored next to production | last confirmed row recovered (RPO 0), cluster online throughout |
| Query tuning | 1,414.8 ms → 85.0 ms with a covering index (×17); another query ×105 with a partial index |
| Database server rebuilt from an empty system | Ansible only; all 405 effective settings identical afterwards |
| Incident drills | 8 of 8 fixed, each with a post-mortem and a countermeasure |

## What runs here

```mermaid
flowchart TB
    mac["Mac<br/>Ansible + Bitwarden CLI"]
    tg["Telegram"]
    subgraph hz["Hetzner Cloud, Falkenstein · private network 10.0.0.0/24"]
        subgraph n1["pg1 · 10.0.0.2"]
            db1[("PostgreSQL 18 + Patroni<br/>usually leader")]
            repo[("pgBackRest repository<br/>10 GB volume")]
        end
        subgraph n2["pg2 · 10.0.0.3"]
            db2[("PostgreSQL 18 + Patroni<br/>usually replica")]
            etcd["etcd"]
            mon["Prometheus · Alertmanager · Grafana"]
        end
    end
    db1 -- "streaming replication<br/>async, TLS" --> db2
    db1 -- "WAL archive, backups" --> repo
    db1 -. "leader lock<br/>TLS, client certificate" .-> etcd
    db2 -. "leader lock<br/>TLS, client certificate" .-> etcd
    mon -- "scrapes exporters" --> db1
    mon -- "alerts" --> tg
    mac -- "SSH" --> hz
```

- **Servers:** two Hetzner CX23 (x86, 40 GB disk) with Ubuntu 26.04. SSH with keys only, Hetzner
  Cloud Firewall plus ufw; database traffic only on the private network.
- **PostgreSQL 18** from the PGDG repository. The application database `appdb` has separate roles
  for the application, reporting, monitoring and schema migrations.
- **High availability:** Patroni 4.1 with etcd 3.5 (one member, on pg2), asynchronous streaming
  replication with replication slots, `pg_rewind` to bring a former leader back. Cluster-wide
  settings are code in `patroni/dcs.yml`. A software watchdog (softdog) resets the leader if its
  Patroni hangs, 5 s before the leader lock in etcd expires.
- **Backup:** pgBackRest 2.60 with WAL archiving from pg1. Full backup on Sundays, differential
  Monday to Saturday, a check every morning. The repository lives on its own volume, compressed
  (zstd) and encrypted (AES-256); two full backups are kept.
- **Monitoring:** node_exporter and postgres_exporter on both servers; Prometheus, Alertmanager and
  Grafana on pg2. 24 alert rules with promtool unit tests, delivered to Telegram. A login probe
  checks every minute that the application roles still get through to the password prompt.
- **TLS:** a private lab CA. Clients, replication and `pg_rewind` connect with `verify-full`. etcd
  accepts clients only over TLS with a certificate of the lab CA (Patroni and dba each have their
  own), and the Patroni REST API speaks HTTPS. The CA key is kept offline in Bitwarden, server keys
  never leave their server.
- **Automation:** Ansible runs on the Mac with one role per building block (21 roles). Secrets are
  read from Bitwarden at run time and are never stored in a file.
- **Updates:** unattended-upgrades installs security updates every day. Packages from universe
  (etcd, Prometheus, Alertmanager, the exporters) get theirs through Ubuntu Pro (free personal
  subscription, esm-apps). etcd is left out and updated by hand with Patroni paused, because it
  holds the leader lock.

## Why it is built this way

- **PostgreSQL:** open source, with mature tools for exactly what a DBA is responsible for:
  replication, backup, monitoring.
- **pgBackRest, not dumps alone:** a dump is a snapshot of one moment and cannot replay what
  happened afterwards. pgBackRest combines physical backups with the WAL archive and so allows
  point-in-time recovery; it compresses, encrypts, works in parallel and verifies the repository.
  Dumps remain useful for single objects and migrations.
- **Patroni, not manual failover:** failing over by hand takes minutes and needs someone awake.
  Patroni watches both nodes, promotes the replica when the leader lock in etcd expires and brings
  the former leader back with `pg_rewind`. Because the lock lives in etcd, only one node can be
  primary at a time.
- **Asynchronous replication:** with a single replica, synchronous replication either blocks
  writes while that replica is unavailable or has to fall back to asynchronous mode in exactly
  that moment. Asynchronous replication keeps the primary writable; the price is that a failover
  can lose the last transactions. Patroni only promotes a replica that is at most 1 MB behind
  (`maximum_lag_on_failover`), and both failover tests lost no data.
- **One etcd member:** accepted for a two-server lab and listed under what is still missing.
- **Watchdog in automatic mode, not required:** without a usable device Patroni keeps running
  unprotected instead of giving up the leader lock; Ansible checks the device. The drill showed the
  price: on a node that had been leader since Patroni started, Patroni 4.1.5 took the watchdog over
  only after a restart and was leader once without it, silently.
- **Ansible with Bitwarden instead of ansible-vault:** no secret in the repository, not even an
  encrypted one.
- **No connection pooler yet:** the measured peak is 5 connections per server. The thresholds for
  revisiting PgBouncer are documented.

## What was measured

| Week | Measurement | Result |
|---|---|---|
| 1 | SSH logins with made-up user names (four days) | 4,557 before the cloud firewall, 0 afterwards |
| 4 | Average per sensor, last 7 days | 1,414.8 ms → 175.4 ms (B-tree) → 85.0 ms (covering index), ×17 |
| 4 | The 10 newest values of one sensor | 0.182 ms with a composite index, ×11 |
| 4 | Alarm values of the last 30 days | 1.3 ms with a partial index (128 kB, 850 times smaller than a full one), ×105 |
| 5 | Logical backup of appdb (790 MB) | pg_dump 28.9 s, file 92 MB; restore 33.6 s |
| 5 | Full backup with pgBackRest | 812.8 MB in 17.9 s, 248.5 MB in the repository |
| 5 | Point-in-time recovery | RTO 57 s (to a time), 51 s (to a restore point), 4 min 4 s (data directory lost); RPO 0 for operator errors, 15 s when the data directory is lost |
| 6 | Building the replica with pg_basebackup | 833 MB in 4.2 s |
| 6 | pg1 powered off | about 30 s without a primary (RTO = lock TTL), RPO 0 |
| 7 | Alert rules tested | 16 rules: 15 triggered for real and resolved, 1 with a promtool test |
| 8 | Failover in drill 3 | pg2 leader after 23 s, RPO 0 (62 of 62 rows) |
| 8 | Client timeouts added after drill 3 | a dead connection ends after about 10 s instead of hanging |
| 8 | Restart of both servers, one after the other | each back in about 20 s, switchovers with a write pause of seconds |
| 8 | pg1 rebuilt with Ansible | replica again from an empty system (ok=113, changed=58), 405 effective settings identical |
| after 8 | WAL of the week 5 UPDATE per compression method (`wal_compression`) | none 656 MB; lz4 362 MB in the same time (chosen); zstd 256 MB in twice the time; pglz 346 MB in twelve times the time |
| after 8 | Patroni frozen on the leader (watchdog test) | server reset 25 s after the last heartbeat, the replica leader about 7 s later; never two primaries |

## What went wrong: eight incidents

Each incident was caused on purpose by a script that also scheduled its own clean-up. Then the
clock started, and the fix had to be found without looking it up. Order as solved, 9 to 14
December 2026.

| # | Incident | Symptom | Cause | Fix and countermeasure | Time to fix |
|---|---|---|---|---|---|
| 1 | Open transaction | web shop queries waited 26 min; the only alert pointed at the exporter | a migration as `postgres` held an ACCESS EXCLUSIVE lock and stayed idle in transaction | lock holder terminated; timeouts for idle transactions and lock waits, lock waits in the log, alert LockWaits | 26 min 09 s |
| 2 | Missing index | dashboard slow, CPU saturated, no alert | covering index dropped; visibility map empty since an earlier VACUUM FULL | `CREATE INDEX CONCURRENTLY` and `VACUUM (ANALYZE)`: 125 ms; DDL logging, alerts HighCpu and SlowQueries | 16 min 52 s |
| 3 | Connections exhausted | web shop locked out for 3 min 26 s, no alert | one service took every slot for normal roles | `CONNECTION LIMIT` per role, reserved slots for monitoring, alert ConnectionsExhausted | 5 min 02 s |
| 4 | Archiving fails | alert after 1 min, 11 WAL segments waiting | a manual dump filled the backup volume | dump removed after checking it, archive complete again; pgBackRest errors now in the server log, alert DiskSpaceCritical | 9 min 43 s |
| 5 | Data disk full | PostgreSQL crashed and restarted itself | a service wrote a debug log until the root disk was full | writer stopped, file emptied; the reserve of the root disk now also covers the group postgres | 5 min 21 s |
| 6 | pg_hba.conf locks out the applications | both application roles rejected, no alert | a maintenance reject rule in Patroni's configuration in etcd | rule removed at the source with `patronictl edit-config`; login probe with alert LoginGateClosed | 17 min 40 s |
| 7 | Primary powered off | failover after 23 s without data loss, but the application hung until it was restarted | no TCP timeouts on the client connections | keepalives and `tcp_user_timeout` in the libpq services | 6 min 15 s |
| 8 | Table dropped by accident | application errors, no alert | a clean-up job as `postgres` with an unset variable dropped the production table | point-in-time restore next to production; the first target was too early, the repeat with the time of the DROP recovered every row; an event trigger now blocks DROP in the application schema | 7 min 59 s |

Five of the eight incidents raised no alert or a misleading one. In six cases the countermeasure
was then tested against the same fault, in the other two with rule tests and probes.

## What is still missing

- **Only one etcd member, on pg2.** If pg2 fails, pg1 cannot renew the leader lock and becomes
  read-only. Production needs three etcd nodes on three machines, so that a majority can decide.
  With more members the peer port needs TLS as well (plain HTTP today, unused with one member).
- **No backup in a second location.** The repository sits on a volume in the same data centre as
  the database; a second repository, for example in object storage, is missing.
- **WAL is archived only from pg1.** While pg2 is the leader, there is no point-in-time recovery
  for that period.
- **No load tests** beyond the synthetic load of the drills.

## Repository layout

| Path | Content |
|---|---|
| `ansible/` | `bootstrap.yml` sets up a fresh server as root, `site.yml` applies all roles, `inventory_check.yml` compares the files here with the servers (read-only); one role per building block under `roles/` |
| `patroni/dcs.yml` | cluster-wide PostgreSQL and Patroni settings, applied to etcd by the role patroni |
| `postgresql/` | per-server settings in `conf.d` and the Debian cluster files |
| `pgbackrest/` | `pgbackrest.conf` without the passphrase, systemd units for backups and checks, check script |
| `prometheus/` | `prometheus.yml`, alert rules and their promtool tests |
| `alertmanager/` | delivery to Telegram and the message template (the chat id is a placeholder) |
| `grafana/` | three dashboards, provisioning and the package source |
| `pg1/`, `pg2/` | server-specific pieces: backup metrics, disk check, drop guard (pg1); login probe and libpq services (pg2) |
| `runbooks/` | step-by-step procedures with an expected result per step: rebuild of pg1, rolling restart, schema migration, etcd update, TLS for etcd and Patroni |
| `scripts/` | shell scripts from week 2 |
| `system/`, `systemd/` | SSH hardening, package sources, private network; drop-ins for Patroni, the exporters, etcd and Grafana |
| `tls/homelab-ca.crt` | certificate of the lab CA (public); its key is not here |

## Using it

Requirements: two Ubuntu 26.04 servers on a private network, reachable as `pg1` and `pg2` through
`~/.ssh/config`, Ansible with the collection community.general, and a Bitwarden vault with the
entries named in `ansible/host_vars`.

```sh
cd ansible
export BW_SESSION="$(bw unlock --raw)"
ansible-playbook bootstrap.yml --limit pg1   # fresh server, as root: base system and user dba
ansible-playbook site.yml --check --diff     # always a dry run first
ansible-playbook site.yml
```

The runbooks in `runbooks/` describe the manual procedures, including the full rebuild of pg1
from an empty system.

## Security

- No passwords, keys or tokens in this repository. The pgBackRest passphrase, the database
  passwords, the Telegram bot token, the Ubuntu Pro token and the CA key live in Bitwarden;
  Ansible writes secret files to the servers through stdin, without temporary files.
- Only private addresses appear here; public IP addresses are left out.
- Commits use a GitHub noreply address.

## Documentation

A detailed German documentation sits outside the repository: an operations log of every step,
the project history with all measurements, and a booklet on the eight incidents. Available on
request.
