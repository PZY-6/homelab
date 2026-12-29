# Homelab

GitOps-managed homelab. Every change goes through Git: pull requests are validated, and merging to `main` deploys Docker Compose stacks to Proxmox-hosted Ubuntu VMs over a private Tailscale network. The VMs are never exposed to the internet.

## Architecture

```
Renovate / me ──PR──▶ GitHub Actions: validate (required check)
                          │ merge to main
                          ▼
                     GitHub Actions: deploy
                          │ 1. validate: docker compose config
                          │ 2. join tailnet via GitHub OIDC (ephemeral node, tag:ci)
                          │ 3. rsync stacks/     ──▶ docker-host:/opt/stacks/
                          │          monitoring/ ──▶ monitoring:/opt/monitoring/
                          │ 4. ssh: docker compose up -d
                          ▼
Proxmox VE (Asus Chromebox 4)
 ├─ Ubuntu VM "monitoring" (Docker)
 │   ├─ core          (Prometheus, Alertmanager, blackbox, Loki, Grafana, exporters)
 │   ├─ agent         (cAdvisor, Alloy → core, for monitoring's own containers)
 │   └─ node-exporter
 └─ Ubuntu VM "docker-host" (Docker, Dockge UI)
     ├─ jellyfin   (Intel QuickSync via /dev/dri)
     ├─ navidrome
     ├─ immich     (QuickSync + OpenVINO; Postgres 18 on local disk)
     ├─ arr        (Prowlarr, Sonarr, Radarr, Lidarr, qBittorrent, slskd, FlareSolverr, Seerr)
     ├─ metube
     ├─ monitoring-agent (node-exporter, cAdvisor, qBittorrent exporter, Alloy → the monitoring VM)
     ├─ /mnt/data   ◀── NFS ── TrueNAS SCALE (media, downloads)
     └─ /mnt/immich ◀── NFS ── TrueNAS SCALE (photo library, own dataset)
```

- **Stacks:** `stacks/<service>/compose.yaml` is deployed to `/opt/stacks/<service>/` on `docker-host`; `monitoring/<stack>/` (compose file plus its config files) to `/opt/monitoring/<stack>/` on `monitoring`. Each VM is a separate deploy job, so one failing never blocks the other.
- **Host config:** `hosts/<machine>/` holds a machine's own OS config (e.g. `docker-host`'s NFS mount units) and an idempotent `install.sh`, run by hand with sudo on that machine. CI validates it on PRs but never deploys it. See [docs/docker-host-nfs.md](docs/docker-host-nfs.md).
- **Secrets:** `.env` files live only on the VM (gitignored). `.env.example` documents each variable.
- **Data placement:** media, downloads and photo libraries live on TrueNAS (NFS). Databases (Postgres, and the arr apps' SQLite) stay on the VM's local disk, because databases on NFS are unsafe.
- **Permissions:** apps that write to NFS run as uid/gid `568` (TrueNAS `apps`), the owner of the existing media.
- **Dockge:** a UI for viewing stacks and occasional manual actions. Git is the source of truth, so manual edits are overwritten on the next deploy.

## How changes flow

1. A change arrives as a PR, either from Renovate or written by hand.
2. `validate` runs `docker compose config` on every stack in `stacks/` and `monitoring/`. It is a required check on `main`.
3. Merging to `main` triggers `deploy`, but only when `stacks/**`, `monitoring/**` or the workflow changes. Both VMs are deployed on every run; unchanged stacks are left as they are. A stack whose config files changed (e.g. `prometheus.yml`) is restarted so it loads them. For the monitoring stack, `validate` also runs each tool's own config check (`promtool`, `amtool`, blackbox, Loki) and checks the Grafana dashboards ([docs/dashboards.md](docs/dashboards.md)). `hosts/` gets `systemd-analyze verify` and `shellcheck`, and is never deployed.
4. Rollback is `git revert <commit>`, which redeploys the previous version. Apps that migrate their database on upgrade (e.g. Navidrome) also need a database backup taken before the merge. Navidrome keeps its last 7 nightly copies in `/opt/stacks/navidrome/backup/`; to take one by hand, run `docker compose run --rm navidrome backup create` in `/opt/stacks/navidrome`.

## Dependency updates (Renovate)

- Images are pinned to `tag@sha256:digest` and actions to commit SHAs, so nothing changes silently.
- PRs that only pin or refresh a digest merge automatically once `validate` passes.
- Version bumps are reviewed by hand: read the release notes, then merge.
- Major image upgrades need approval on the Dependency Dashboard issue.
- Grafana's Alertmanager plugin (`GF_PLUGINS_PREINSTALL_SYNC` in `monitoring/core/compose.yaml`) is pinned by hand: Renovate can't track grafana.com plugins ([docs/dashboards.md](docs/dashboards.md#the-alert-list-plugin)).
- Database images (e.g. Immich's Postgres) are never updated by Renovate. They change only by hand, with a dump and restore.
- Immich server and machine-learning images are updated together in one PR.
- Renovate commits through the GitHub API, so its commits show as Verified.

## Repository protection

- The `main` ruleset blocks force pushes and deletion, requires `validate` and requires signed commits. Repository admins can bypass it.
- PRs never deploy. PRs from forks get no secrets and no OIDC token.
- Workflows have read-only `contents` permission. Only the deploy job may request an OIDC token.

## Configuration

**Repository variables** (not sensitive; access is enforced by the Tailscale credential's Subject):

| Variable | Purpose |
|---|---|
| `TS_OIDC_CLIENT_ID` | Client ID of the Tailscale OIDC trust credential |
| `TS_OIDC_AUDIENCE` | Audience of that credential |

**Repository secrets** (masked in the public Actions logs):

| Secret | Purpose |
|---|---|
| `HOME_LAB_HOST` | Tailscale IP of `docker-host` |
| `MONITORING_HOST` | Tailscale IP of `monitoring` |
| `HOME_LAB_USERNAME` | Deploy user, the same on both VMs |
| `HOME_LAB_SSH_KEY` | Private key whose public half is in that user's `authorized_keys` on both VMs |

## Tailscale

**Policy.** CI runners can only reach SSH on the two VMs:

```jsonc
{
  "tagOwners": { "tag:ci": ["autogroup:admin"] },
  "hosts":     { "docker-host": "<vm-tailscale-ip>", "monitoring": "<vm-tailscale-ip>" },
  "grants": [
    { "src": ["autogroup:member"], "dst": ["*"],           "ip": ["*"] },
    { "src": ["tag:ci"],           "dst": ["docker-host"], "ip": ["tcp:22"] },
    { "src": ["tag:ci"],           "dst": ["monitoring"],  "ip": ["tcp:22"] }
  ]
}
```

**OIDC trust credential.** In the admin console, go to Settings → Trust credentials → Credential → OpenID Connect and set:

- Issuer: GitHub Actions
- Scope: Auth Keys → Write, with tag `tag:ci`
- Subject: `repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`

GitHub's `sub` claim includes the numeric owner and repo IDs. The plain form `repo:<owner>/<repo>:ref:refs/heads/main` is rejected with a 403 during token exchange.

## Adding a stack

1. Create `stacks/<name>/compose.yaml`. Use an explicit image tag and `${VARIABLE}` syntax for any secret values.
2. Add `stacks/<name>/.env.example` with placeholder values.
3. If the stack needs real values, create `/opt/stacks/<name>/.env` on the VM. Otherwise the first deploy copies it from `.env.example`. Mark placeholder secrets as `change-me`: the deploy refuses to copy an example file containing it.
4. If the stack is a **service** (something a person opens, see `GLOSSARY.md`):
   - give every container that belongs to it the label `homelab.service: <service>`, which monitoring copies onto container metrics and logs;
   - add its probe to the `blackbox-http` job in `monitoring/core/prometheus/prometheus.yml`, on a no-login health endpoint, with `instance`, `service` and `container` labels, plus `ui`: its web UI's Tailscale address, which the Service dashboard links to (if the port changes, update both the target and `ui`);
   - if it exposes metrics, add a scrape job with the same labels. A metrics port published on docker-host must not clash: taken are 8090 (cAdvisor), 8091/8092 (Immich), 8093 (qBittorrent exporter), 9100 (node-exporter), 12345 (Alloy), besides the services' own ports.
5. Open a PR. Once `validate` passes, merge to deploy.

A monitoring stack works the same way under `monitoring/<name>/`, with `/opt/monitoring/<name>/.env` on the monitoring VM.
