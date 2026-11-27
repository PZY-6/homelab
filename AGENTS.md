# Homelab Infrastructure — AGENTS.md

## Architecture
- **Host:** Asus Chromebox 4 (`amd64` architecture) running Proxmox VE.
- **Docker Host:** Ubuntu VM (4 vCPU / 50GB disk) with stacks managed via Dockhand.
- **Hardware Acceleration:** Intel QuickSync (QSV) via PCIe Passthrough (`/dev/dri`).
  - Hardware group GIDs on the VM: `video` (44), `render` (991).
- **Media Storage:** TrueNAS SCALE mounted via NFS on the VM (e.g., `/mnt/data/*`).

## Repository Conventions
- Each service lives in `stacks/<service-name>/compose.yaml`.
- Persistent container data on the server is stored in `/opt/appdata/<service-name>/`.
- Whenever an environment variable is added to a `compose.yaml`, always update the corresponding `.env.example` with placeholder values.

## Strict Rules for the Agent
1. **No plaintext secrets:** Never write passwords, API keys, or tokens in `compose.yaml` or `.env.example` files. Always use the `${VARIABLE_NAME}` syntax.
2. **NFS and Database Protection:** Never suggest or execute destructive commands (`rm -rf`, `docker volume rm`) on `/mnt/` paths or database volumes.
3. **Image Versions:** Always use `amd64`-compatible images and explicit version tags (avoid silent changes to PostgreSQL major versions).
4. **Hardware Passthrough:** For media/AI apps8 always include `devices: ["/dev/dri:/dev/dri"]` and `group_add` with the `video` and `render` GIDs.
5. **Compose Validation:** Always run `docker compose -f stacks/<service-name>/compose.yaml config --quiet` after editing any Compose file to verify syntax before finishing.