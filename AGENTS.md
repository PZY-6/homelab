# Homelab Infrastructure — AGENTS.md

## Architecture
- **Host:** Asus Chromebox 4 (`amd64` architecture) running Proxmox VE.
- **Docker Host:** Ubuntu VM (4 vCPU / 50GB disk) with stacks deployed by GitHub Actions over Tailscale (GitOps). Dockge (`/opt/stacks`) is used for viewing and ad-hoc management only; manual edits there are overwritten on the next deploy.
- **Hardware Acceleration:** Intel QuickSync (QSV) via PCIe Passthrough (`/dev/dri`).
  - Hardware group GIDs on the VM: `video` (44), `render` (991).
- **Media Storage:** TrueNAS SCALE mounted via NFS on the VM (e.g., `/mnt/data/*`).
  - NFS files are owned by uid/gid `568` (TrueNAS `apps`): containers writing there run as `568:568`.
  - Databases (Postgres, SQLite) always live on local disk under `/opt/stacks/<service>/`, never on NFS.
- **CI/CD:** GitHub Actions joins the tailnet via Tailscale OIDC (repo variables `TS_OIDC_CLIENT_ID` / `TS_OIDC_AUDIENCE`); Renovate manages image/action updates; `validate` is a required check on `main`.

## Repository Conventions
- Each service lives in `stacks/<service-name>/compose.yaml`.
- Persistent container data on the server is stored in `/opt/stacks/<service-name>/`.
- Whenever an environment variable is added to a `compose.yaml`, always update the corresponding `.env.example` with placeholder values.
- A machine's own OS config (e.g. systemd units) lives in `hosts/<machine>/`, laid out like the target filesystem (`hosts/docker-host/etc/...` → `/etc/...`), with an idempotent `install.sh`. CI validates it (`systemd-analyze verify`, `shellcheck`) but never deploys it: the owner runs `install.sh` by hand with sudo. Keep `hosts/` out of the deploy workflow's `paths`.
- **Comments are one line, and only for a *why* the code can't show** (a non-obvious value, a gotcha). Reasoning, history and how a tool behaves go in `docs/`, the issue or the PR; a file may point to its doc once, at the top.

## Remote Diagnostics (SSH)
- **You are not on the homelab LAN.** `192.168.1.x` addresses don't answer from the agent's machine; reach the machines over Tailscale. Look up an address with `tailscale ip -4 <name>` (Tailscale names: `docker-host`, `monitoring`, `chromebox4`, `truenas-scale`) and only use it for local commands.
- **Tailscale IPs are private:** never write them into the repo, commits, PR or issue text, or requests to outside services; mask them in output you show. Configs that run on the machines (e.g. Prometheus targets) keep using the LAN addresses.
- You have access to the target Ubuntu VM via the SSH alias `ssh homelab`, and to the monitoring VM via `ssh monitoring`.
- **Read-Only Policy:** Use `ssh homelab` strictly for diagnostics and inspection (e.g., `docker ps`, `docker logs`, `ls`, `cat`, `df -h`, `getent group video render`, checking `/mnt/` mounts or existing `/opt/stacks/` paths).
**No Remote Mutations:** Never modify files, restart containers, create directories, or run `sudo` commands over SSH. All infrastructure changes must be made locally in this Git repository and deployed via the GitHub Actions workflow (`.github/workflows/deploy-stacks.yml`).

## Strict Rules for the Agent
1. **No plaintext secrets:** Never write passwords, API keys, or tokens in `compose.yaml` or `.env.example` files. Always use the `${VARIABLE_NAME}` syntax for secrets and sensitive values. The `environment` attribute in `compose.yaml` is allowed for application configuration values (e.g., `ND_PORT`, `PUID`, `PGID`).
2. **NFS and Database Protection:** Never suggest or execute destructive commands (`rm -rf`, `docker volume rm`) on `/mnt/` paths or database volumes.
3. **Image Versions:** Always use `amd64`-compatible images and explicit version tags (avoid silent changes to PostgreSQL major versions).
4. **Hardware Passthrough:** For media/AI apps8 always include `devices: ["/dev/dri:/dev/dri"]` and `group_add` with the `video` and `render` GIDs.
5. **Compose Validation:** Always run `docker compose -f stacks/<service-name>/compose.yaml config --quiet` after editing any Compose file to verify syntax before finishing.

## Agent skills

### Issue tracker

Issues live in GitHub Issues on `PZY-6/homelab` (public), managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root, created lazily. See `docs/agents/domain.md`.
