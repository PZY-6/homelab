# Homelab

A single-household homelab: one Proxmox box running two VMs, plus a NAS, serving media, photos and their monitoring.

## Machines

Each machine has exactly one name. It's used everywhere: in conversation, metric labels, dashboards and alerts.

**chromebox4**:
The Asus Chromebox 4 running Proxmox VE, which hosts **docker-host** and **monitoring**.
_Avoid_: Proxmox host, host, the Chromebox (except when you mean the physical box)

**docker-host**:
VM 100 on **chromebox4**, where all the user-facing services run.
_Avoid_: Docker VM, homelab VM, the VM

**monitoring**:
VM 101 on **chromebox4**, where the metrics, logs, dashboards and alerting run. It's kept separate so it survives problems on **docker-host**.
_Avoid_: monitoring VM (fine in prose, but the name is **monitoring**), observability VM

**truenas**:
The TrueNAS SCALE NAS that holds the media, downloads and photos, which **docker-host** uses over NFS.
_Avoid_: NAS (fine in prose), storage server, TrueNAS box

## What runs on the machines

**service**:
Something a person or another machine opens or connects to at one address on a machine, e.g. Jellyfin, Sonarr, Dockge, the Proxmox UI, truenas's NFS shares. Admin UIs are services too. A service owns one or more **containers**, including helpers nobody opens directly: Immich is one service made of its server, machine learning, Postgres and Redis.
_Avoid_: app (fine in prose), stack, UI

**container**:
One running Docker container. A container belongs to at most one **service**: Immich's Postgres belongs to Immich, FlareSolverr to Prowlarr (it exists only for Prowlarr). The monitoring plumbing that collects and stores metrics and logs belongs to no service; Grafana, where people look at them, is a service.
_Avoid_: service (when you mean a single container), app

## Alerts

**critical**:
An alert that needs acting on now: it makes the phone ring and repeats until it's fixed.
_Avoid_: error, page, urgent

**warning**:
An alert that needs acting on within days: it arrives silently.
_Avoid_: info, minor, low

**Watchdog**:
The always-firing "monitoring is alive" alert, sent to an outside service that raises the alarm when it stops arriving. It catches the failures monitoring can't report itself, like **chromebox4** being down.
_Avoid_: heartbeat (fine in prose), dead man's switch (fine in prose)
