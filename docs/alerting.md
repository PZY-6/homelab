# Alerting: Telegram, healthchecks.io and the secret files

Alerts go from Prometheus to Alertmanager on **monitoring**, then to one Telegram group. The **Watchdog** pings healthchecks.io every minute, so healthchecks.io raises the alarm when monitoring itself can't. Proxmox sends its own job errors to the same group. The spec is #36.

## Telegram group and healthchecks.io

- One Telegram **supergroup** holds both senders: the Alertmanager bot and healthchecks.io's own bot. Create it as a supergroup straight away: Telegram gives a group a new chat ID when it gets upgraded later, and the chat-ID file would then be wrong.
- Never mute, archive or leave the group: it's the one thing both alert paths share.
- healthchecks.io check "homelab-watchdog": period 1 minute, grace 5 minutes, Telegram integration connected to the group.

## Secret files

They live in `/opt/monitoring/core/secrets/` on **monitoring**, are mounted read-only at `/run/secrets` in Alertmanager, and never go in Git (the folder is git-ignored) or in `.env`. Deploys never touch them: the rsync doesn't delete and the folder isn't in the repo.

| File | Content |
|---|---|
| `telegram_bot_token` | the Alertmanager bot's token, from @BotFather |
| `telegram_chat_id` | the group's chat ID: negative, `-100…` for a supergroup. Post in the group, then read it from `https://api.telegram.org/bot<token>/getUpdates` |
| `healthchecks_ping_url` | the check's ping URL, `https://hc-ping.com/<uuid>` |
| `healthchecks_fail_url` | the same URL with `/fail` |

Each file holds only the raw value on one line: no `KEY=`, no quotes. Alertmanager runs as `nobody`, so the folder is `65534:65534` mode `0500` and the files `0400`.

Create them, or replace one, on **monitoring** in bash (the values aren't echoed or kept in the shell history):

```bash
sudo install -d -o 65534 -g 65534 -m 0500 /opt/monitoring/core/secrets
for f in telegram_bot_token telegram_chat_id healthchecks_ping_url healthchecks_fail_url; do
  read -rsp "$f: " v; echo
  printf '%s' "$v" | sudo install -o 65534 -g 65534 -m 0400 /dev/stdin "/opt/monitoring/core/secrets/$f"
done
unset v
sudo -u nobody sh -c 'for f in /opt/monitoring/core/secrets/*; do test -r "$f" && echo "ok $f"; done'
```

After changing a file, restart Alertmanager (`docker restart alertmanager`) so no old value lingers.

## Routing

| Alert | Goes to | Repeats |
|---|---|---|
| `Watchdog` | healthchecks.io ping URL only | every minute |
| `AlertmanagerNotificationsFailing` | healthchecks.io `/fail` only | when it fires again |
| `severity=critical` | Telegram, with sound | every 4 h |
| `severity=warning` | Telegram, silent | every 24 h |

- One message per `alertname` + machine, about 30 s after the first alert fires; Telegram also gets a ✅ resolved message.
- Hidden while the cause is alerting: everything else on a machine while its `HostDown` fires (except the Watchdog and the delivery check), docker-host's `TruenasShareMissing` and `HostDown` while truenas's NFS probe is down (Docker waits for the shares at boot), the Watchdog while `AlertmanagerNotificationsFailing` fires, and a warning while the critical with the same name, machine and file system fires.
- **Telegram failing.** The `/fail` ping marks the check down at once, and the Watchdog is held back while `AlertmanagerNotificationsFailing` fires, so the check stays down until Telegram works again: expect one "down" message from healthchecks.io, and one "up" when delivery is back.
  - A failure only shows while something is being sent: Alertmanager retries an undelivered alert every `group_interval` (5 min), each attempt failing after up to 5 min, so the rule looks back 10 min and doesn't flap between attempts. It clears about 10 min after the last failure.
  - A bot broken while nothing fires goes unnoticed until the next alert tries to go out.

## Proxmox job errors

Proxmox 9 posts its own `error` notifications (failed backups, replication, fencing) straight to the same group, without Alertmanager. It's set up by hand in the UI, **Datacenter → Notifications**; the token lives only in the target's secret store.

Target **Webhook** `telegram`:

| Field | Value |
|---|---|
| Method | `POST` |
| URL | `https://api.telegram.org/bot{{ secrets.token }}/sendMessage` |
| Headers | `Content-Type: application/json` |
| Secrets | `token` = the Alertmanager bot's token, `chat_id` = the group's chat ID |

Body:

```json
{
  "chat_id": "{{ secrets.chat_id }}",
  "text": "🔴 Proxmox {{ fields.hostname }}: {{ escape title }}"
}
```

- Only the title is sent: a failed backup's message carries the job log, and Telegram rejects anything over 4096 characters, so the alert would be lost. The full log still goes to `mail-to-root`.
- No `parse_mode`: Telegram treats the text as plain, so no HTML escaping is needed; `escape` keeps the JSON valid.

Matcher `errors-to-telegram`: match severity `error` only, any type, target `telegram`. `default-matcher` → `mail-to-root` stays as it is; successful backups are `info`, so they never reach Telegram.

A failed delivery here only shows in the Proxmox task log: `AlertmanagerNotificationsFailing` doesn't see it.

## Rules

| Area | Alert | Severity | Fires when |
|---|---|---|---|
| hosts | `HostDown` | critical | a node exporter (docker-host, monitoring, chromebox4) is down for 5 min; for truenas, its UI **and** NFS probes both fail for 5 min |
| services | `ServiceDown` | critical | a blackbox probe fails for 5 min |
| services | `TargetDown` | warning | any scrape but a node exporter or a blackbox probe fails for 10 min |
| hosts | `MemoryPressure` | warning | docker-host or monitoring has < 10 % RAM available for 15 min |
| hosts | `ChromeboxHot` | warning | chromebox4's CPU package is above 85 °C for 10 min |
| hosts | `GuestNotBackedUp` | warning | a Proxmox guest is in no backup job |
| containers | `ContainerRestartLoop` | warning | a container restarts more than 3 times in 15 min |
| monitoring | `PrometheusStorageNearCap` | warning | Prometheus storage is above 80 % of its size cap for 1 h |
| monitoring | `TruenasMetricsStale` | warning | truenas hasn't pushed metrics for 10 min |
| storage | `DiskFull` | critical / warning | a file system on docker-host, monitoring or chromebox4 is above 90 % / 80 % full for 5 min (`/boot`, EFI, tmpfs, fuse and NFS excluded) |
| storage | `TruenasPoolFull` | critical / warning | truenas's pool `main` is above 70 % / 60 % full for 5 min |
| storage | `ThinPoolFull` | critical | the Proxmox storage `local-lvm` is above 85 % full for 5 min |
| storage | `TruenasShareMissing` | critical | `/mnt/data` or `/mnt/immich` is absent from docker-host's file systems, or reports a device error, for 5 min |

- `HostDown` carries only `instance`, so it hides everything else on that machine. On docker-host it also fires while Docker is held back at boot by missing shares: see [NAS down at boot](docker-host-nfs.md#nas-down-at-boot).
- One `HostDown` rule covers every machine, with the description picked by `instance`: `promtool check config` fails on several rules with the same name and labels.
- `MemoryPressure` skips **chromebox4**: its two VMs get 13 of its 15.5 GB and QEMU keeps all of it resident, so it sits at 6 to 15 % available (9.4 % on average over a week in December 2026) without anything being wrong. The VMs' own `MemoryPressure` covers what their services run out of.
- `PrometheusStorageNearCap` compares blocks + head chunks + WAL (what the size cap counts) to the configured cap, read from `prometheus_tsdb_retention_limit_bytes`, so it follows a change of `--storage.tsdb.retention.size`; with no size cap set it never fires.
- Loki has no size cap, only 14 days of retention: its disk use is covered by `DiskFull` on **monitoring**'s `/` (#49).
- `TargetDown` skips the probe jobs (`blackbox-http`, `blackbox-tcp`): their `up` is blackbox's own health, labelled with each probed machine, so a dead blackbox would give one warning per machine. Its own `blackbox` job reports it once, on **monitoring**. While it's down `ServiceDown` and truenas's `HostDown` can't fire, since there's no `probe_success`.
- `ContainerRestartLoop` counts restarts by the restart policy: they keep the container's Docker ID, so one series whose start time changes. A deploy that recreates the container starts a new series, so it doesn't count; one that restarts the stack for a changed config file counts as one restart.
- `TruenasMetricsStale` counts from graphite-exporter's start while its last-processed timestamp is still 0 after a restart, so a restart alone doesn't fire it, but truenas not pushing within 10 min of it does.
- `GuestNotBackedUp` reads Proxmox's count of guests not covered by any backup job; it's 0 when every VM is in a job.
- A critical/warning pair shares one `alertname` and differs only in `severity`, so the critical hides the warning.
- **Pool fill.** An NFS mount reports each dataset as its own used space plus the pool's free space, so its used % isn't the pool's (that's why `DiskFull` skips NFS). `TruenasPoolFull` computes `1 − free / usable`:
  - "free" is the space available on `/mnt/data`, the same on every dataset of the pool;
  - "usable" is a constant in the recording rule `pool:truenas_pool_used:ratio`, pool `main`'s used + available from `zfs list -Hp -o used,avail main` on truenas: 8037493529168 bytes on 2026-12-18. Rerun it and update the rule when disks change. It can't be read live: TrueNAS 25.04's Graphite export has no pool capacity (25.10 adds it), and an NFS mount's size is only its dataset's used + the pool's free space.
  - **Planned:** truenas will be upgraded to 25.10. Its Graphite export then carries pool `main`'s capacity: map it in `graphite-exporter/mapping.yml`, read it in `pool:truenas_pool_used:ratio` instead of the constant, and drop the constant and its `zfs list` step.
  - It reads docker-host's mount, so it goes quiet while the share is missing; `TruenasShareMissing` covers that.
- `TruenasShareMissing` links [NAS down at boot](docker-host-nfs.md#nas-down-at-boot). It's hidden while truenas's NFS probe fails (that `ServiceDown` is the cause) and while docker-host's `HostDown` fires (no node exporter, so every mount looks absent). A share stuck on a `hard` mount shows as a device error: node-exporter gives up on it after 5 s.

## Tests

- `prometheus/rules/<area>.rules.yml` each need an `<area>.test.yml` beside them (promtool); CI fails a rules file without one.
- `alertmanager/routes.test` lists routing cases (amtool); only an exact receiver match passes.

## Live checks

- healthchecks.io stays green after a deploy.
- Stop Alertmanager: a healthchecks.io message arrives within about 6 minutes.
- A test alert reaches Telegram, then its resolved message:

  ```bash
  docker exec alertmanager amtool alert add TestAlert severity=warning instance=monitoring \
    --annotation=description="Test, ignore" --end="$(date -u -d '+2 min' +%Y-%m-%dT%H:%M:%SZ)" \
    --alertmanager.url=http://localhost:9093
  ```

- A wrong `telegram_chat_id` (with a test alert firing) makes healthchecks.io report a failure once Alertmanager's retries run out (up to about 5 minutes); the check stays down until the right ID is back and Alertmanager restarted, then turns green about 10 minutes later.
- Host and service rules, on docker-host (stops are temporary; start them again after):
  - `docker stop metube`: a 🔴 `ServiceDown` arrives about 5½ minutes later, and a ✅ resolved one after `docker start metube`.
  - A probe to a closed port fires: a stopped container's port refuses connections, so the `metube` check above is that case (Prometheus shows `probe_success{service="metube"} 0` within a minute).
  - `docker stop metube node-exporter`: one 🔴 `HostDown` for docker-host arrives, and no `ServiceDown` for metube while it fires. Start `metube` before `node-exporter`, or its `ServiceDown` arrives once `HostDown` clears.
- `DiskFull`, on monitoring, with a small throwaway file system (node-exporter sees new mounts):

  ```bash
  truncate -s 200M /tmp/fill.img && mkfs.ext4 -q -m 0 /tmp/fill.img
  sudo mkdir -p /mnt/fill-test && sudo mount -o loop /tmp/fill.img /mnt/fill-test
  size=$(df --output=size -B1 /mnt/fill-test | tail -1)
  sudo fallocate -l $((size * 85 / 100)) /mnt/fill-test/fill   # a 🟡 warning about 5½ minutes later
  sudo fallocate -l $((size * 95 / 100)) /mnt/fill-test/fill   # a 🔴 critical; the warning stays hidden while it fires
  sudo umount /mnt/fill-test && rm /tmp/fill.img               # both resolve
  ```

- Storage, during the NAS-down boot test of [docker-host-nfs.md](docker-host-nfs.md) (NFS stopped on truenas, its UI still up), the alerts arrive in this order:
  1. `ServiceDown` nfs on truenas while truenas's NFS is down, with no `TruenasShareMissing` and no `HostDown` docker-host;
  2. `HostDown` docker-host once truenas is back but Docker is still waiting for its manual start.

  With truenas switched off instead, step 1 is `HostDown` truenas: it hides that `ServiceDown`, which still hides docker-host's alerts.
- Proxmox: the **Test** button on the `telegram` target delivers a message (it skips the matchers). A backup to a missing storage checks the matcher end to end.
