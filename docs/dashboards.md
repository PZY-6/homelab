# Dashboards: provisioned from Git

Grafana on **monitoring** loads its dashboards from this repo and nowhere else. The spec is #73.

## How provisioning works

- Each dashboard is a plain JSON file in `monitoring/core/grafana/dashboards/`, one file per dashboard, named after its UID.
- The provider `monitoring/core/grafana/provisioning/dashboards/dashboards.yml` puts them all in one folder, **Homelab**, with `allowUiUpdates: false`: Grafana refuses to save or delete them from the UI, so a deploy never loses an edit made there.
- The deploy copies the files to `/opt/monitoring/core/grafana/dashboards/` and restarts the core stack. Grafana also re-reads the folder every 30 s.
- Removing a file from the repo doesn't remove the dashboard: the deploy's rsync never deletes. Delete the file on monitoring too (`/opt/monitoring/core/grafana/dashboards/`); Grafana then removes the dashboard.
- Grafana's home page is the Overview, from `GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH` in `compose.yaml`. Grafana renders it from the same file at `/d/default-home-dashboard/…`, and that page can't be saved either.
- Data sources are referenced by their fixed UIDs from `provisioning/datasources/datasources.yml`: `prometheus`, `loki`, `alertmanager`, `alertmanager-alerts`.

### Conventions

- A fixed `uid`, never changed: links from other dashboards, Telegram and these docs use it. The ones still to come (#73): `homelab-containers`, `homelab-truenas`, `node-exporter-full`, `proxmox`.
- Tagged `homelab`, with a dashboard-links dropdown on that tag, so every dashboard links to the others.
- Our own dashboards default to the last 6 h and refresh every 30 s, the scrape interval.
- Labels as in [GLOSSARY.md](../GLOSSARY.md): `instance` is the machine, `service` and `container` as on probes, containers and logs.

### Classic and V2 files

Grafana has two dashboard formats, and the folder can hold both:

- **Classic**: the UID is the top-level `uid`, data sources are referenced by `uid`. The default choice.
- **V2 resource** (`apiVersion: dashboard.grafana.app/v2`): the UID is `metadata.name`, data sources are referenced by `name` (which holds the UID). Only this format has show/hide rules, so the Service dashboard uses it.

### The alert list plugin

Panels can't query Grafana's built-in Alertmanager data source: it only drives the Alerting pages (silences, Choose Alertmanager). The Overview's alert table uses the [camptocamp Alertmanager data source](https://grafana.com/grafana/plugins/camptocamp-prometheus-alertmanager-datasource/) instead, as `alertmanager-alerts`, which reads Alertmanager's `/api/v2/alerts`.

- It's installed at Grafana's start from `GF_PLUGINS_PREINSTALL_SYNC` in `compose.yaml`, pinned to a version. Renovate can't track grafana.com plugins: check its changelog when updating Grafana, and bump the version there by hand.
- Grafana doesn't start if the download fails, so the first start, a version bump or a new `grafana-data` volume needs grafana.com reachable. Later restarts use the copy already in the volume.
- It reports an alert's state as `active` or `suppressed`, not which of silenced or inhibited: Alertmanager's UI shows that.

## Editing a dashboard

1. In Grafana, open the dashboard from **Dashboards → Homelab** and save a scratch copy of it in another folder (**Edit → Save dashboard → Save as copy**): provisioned dashboards can't be saved.
2. Edit the copy.
3. **Export → Export as JSON**, in the format the file already has (**Classic** or **V2 Resource**, see [above](#classic-and-v2-files)), with the option to share it with another instance off: it would replace the data source UIDs with `${DS_…}` placeholders.
4. Replace the file in `monitoring/core/grafana/dashboards/` with the export, and set back the original UID and title (the copy has its own). In a V2 file, keep only `name` under `metadata` and drop `status`.
5. Open a PR; once merged, delete the scratch copy.

A new dashboard follows the same steps, with a new file and a new UID, and a line in the list below.

### What `validate` checks

`.github/scripts/check-dashboards.sh` runs on every PR. Each dashboard file must:

- be one valid JSON object;
- have a valid UID (`uid`, or `metadata.name` in a V2 file; 1 to 40 letters, digits, `-` or `_`) no other dashboard uses;
- contain no `${DS_` placeholder;
- reference data sources only by the provisioned UIDs (or Grafana's built-in ones, expressions included), never by display name, variable or no UID at all;
- set a data source on every panel with queries (or on each of its queries, always for a Mixed panel or in a V2 file), query, ad hoc or group-by variable, and annotation: without one, Grafana silently uses the default.

It reads subfolders too, like Grafana.

## Dashboards

| Dashboard | UID | What it's for |
|---|---|---|
| Homelab Overview | `homelab-overview` | Grafana's home page: is everything fine? |
| Service | `homelab-service` | One service, picked from a dropdown: probe, containers, app metrics, logs |

### Homelab Overview

- **Machines**: one tile per machine. chromebox4, docker-host and monitoring are up while their node exporter answers; truenas while its UI **or** its NFS probe answers, like `HostDown`.
- **Services**: one tile per probe, grouped by machine. A tile goes red at the first failed probe, so within about a minute; `ServiceDown` waits 5 minutes. A red tile without an alert means "not 5 minutes yet". Clicking a tile opens the Service dashboard for it.
- **Active alerts**: what Alertmanager holds, firing and suppressed (silenced or inhibited), except the always-firing `Watchdog`.
- **Disk space**: bars coloured at the alert thresholds ([alerting.md](alerting.md#rules)): file systems 80 / 90 % (`DiskFull`), the `local-lvm` thin pool 85 % (`ThinPoolFull`), pool `main` 60 / 70 % (`TruenasPoolFull`), Prometheus storage 80 % of its 8 GB cap (`PrometheusStorageNearCap`).
- **CPU and RAM**: small trends per machine.

Keep the time range on **Last 6 hours** for live status. The tiles and disk-space bars show the state at the end of the selected range, so with a fixed one (e.g. after dragging across a chart) they show an old state, even while refreshing. **Active alerts** ignores the range and always shows what's firing now.

### Service

- **Service** lists every probed service, so a new probe in `prometheus.yml` shows up by itself.
- **Probe**: up or down now, its history, and how long the probe takes. Clicking the up/down panel opens the service's web UI in a new tab, at its Tailscale name (so the device needs Tailscale). The address is the `ui` label on the service's probe in `prometheus.yml`; without one (nfs) there's no link.
- **Containers**: CPU, RAM and restarts of each container with that `service` label, helpers included. Restarts are counted like `ContainerRestartLoop` ([alerting.md](alerting.md#rules)): a recreated container (e.g. an image update) doesn't count, a restarted one does, also when a deploy restarts a stack for a changed config file.
- **App metrics**: one row each for Immich (both workers), Navidrome, slskd and qBittorrent, shown only for that service. Immich's failed jobs are counted since it last started, not over the time range.
- **Logs**: every container of the service, the newest 500 lines of the time range. Some rarely log: qBittorrent only when it starts, so "No data" there is normal. Loki keeps 14 days and refuses ranges over about 30.

**Containers** and **Logs** are hidden for services that aren't containers (proxmox, truenas, nfs). A hidden variable, `probe_container`, decides: it's the `container` label on the service's probe, so a stopped container still shows its rows.

### Searching logs freely

There's no logs dashboard: use Grafana's built-in **Drilldown → Logs** to browse by label without writing a query, or **Explore** with the Loki data source for LogQL. Both reach every container and the system journals, plumbing included.

## Live checks

- After a deploy, Grafana opens on the Overview. In **Dashboards → Homelab** it's marked provisioned, and saving it is refused.
- Grafana's log has no provisioning or plugin-install errors (this prints nothing):

  ```bash
  docker logs grafana 2>&1 | grep -E 'logger=(provisioning|plugin\.(installer|backgroundinstaller))' | grep -E 'level=(error|warn)'
  ```

- With everything up, every machine and service tile is green (4 and 16 in December 2026).
- On docker-host, `docker stop metube`: its tile turns red within about a minute; `docker start metube` turns it green again.
- Clicking a service tile opens the Service dashboard with that service selected.
- In the Service dashboard, clicking the up/down panel opens the service's web UI; for `nfs` it does nothing.
- In the Service dashboard, `immich` shows its four containers, both workers and logs from all four containers (over the last 7 days: some rarely log); `sonarr` shows no app metrics row; `nfs` and `proxmox` show only their probe.
- The Active alerts table matches Alertmanager's UI (`http://monitoring:9093`, with **Silenced** and **Inhibited** ticked), apart from the `Watchdog`. The metube test above shows `ServiceDown` there about 5½ minutes after the stop; a silence on it turns its state to `suppressed`.
- Each disk-space bar is the colour its alert would be: compare with the thresholds above, or with the `DiskFull` test in [alerting.md](alerting.md#live-checks), whose throwaway file system shows up in **File systems**.
- A PR with a dashboard that breaks one rule (bad JSON, a duplicate UID, a leftover `${DS_PROMETHEUS}`, an unknown data source UID) fails `validate`.
