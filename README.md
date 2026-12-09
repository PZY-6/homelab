# homelab

GitOps-managed homelab: pushing to `main` validates and deploys Docker Compose stacks to a Proxmox-hosted Ubuntu VM over a private Tailscale network.

## Architecture

```
GitHub (main) ──push──▶ GitHub Actions
                          │ 1. validate: docker compose config
                          │ 2. join tailnet via OIDC (ephemeral node, tag:ci)
                          │ 3. rsync stacks/ ──▶ /opt/stacks/
                          │ 4. ssh: docker compose up -d
                          ▼
Proxmox VE (Asus Chromebox 4)
 └─ Ubuntu VM "docker-host" (Docker, Dockge UI)
     ├─ jellyfin   (Intel QuickSync via /dev/dri)
     ├─ navidrome
     └─ /mnt/data  ◀── NFS ── TrueNAS SCALE
```

- **Stacks:** `stacks/<service>/compose.yaml`, deployed to `/opt/stacks/<service>/` on the VM.
- **Secrets:** `.env` files live only on the VM (gitignored); `.env.example` documents each variable.
- **Validation:** pre-commit hooks (YAML lint, whitespace, `docker compose config`) locally and in CI.
- **Updates:** Renovate opens PRs for pinned image tags (`renovate.json5`).
- **Network:** the VM is not exposed to the internet; CI reaches it through a short-lived, tag-scoped Tailscale node.

## CI secrets

| Secret | Purpose |
|---|---|
| `TS_OAUTH_CLIENT_ID` / `TS_AUDIENCE` | Tailscale OIDC trust credential (workload identity federation, scope `auth_keys`, tag `tag:ci`); no Tailscale secret is stored in GitHub |
| `HOME_LAB_HOST` | Tailscale IP or MagicDNS name of the VM |
| `HOME_LAB_USERNAME` | Deploy user on the VM |
| `HOME_LAB_SSH_KEY` | Private key whose public half is in the user's `authorized_keys` |

## Tailscale policy

```jsonc
{
  "tagOwners": { "tag:ci": ["autogroup:admin"] },
  "grants": [
    { "src": ["tag:ci"], "dst": ["<vm-tailscale-ip>"], "ip": ["tcp:22"] }
  ]
}
```
