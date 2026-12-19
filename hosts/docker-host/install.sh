#!/usr/bin/env bash
# Applies docker-host's host config from Git. Run by hand on docker-host:
#
#   sudo hosts/docker-host/install.sh
#
# Idempotent: safe to run any number of times, and it reports every step as
# "changed" or "unchanged". It installs and enables units only. It never
# edits /etc/fstab and never starts, stops or restarts Docker or the mounts:
# the runbook (docs/docker-host-nfs.md) does that.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Mount units to enable (each is also copied below, like every file in etc/)
mounts=(mnt-data.mount mnt-immich.mount)

report() { printf '%-9s %s\n' "$1" "$2"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

# 1. Copy every file under etc/ to the same path under /etc, only when it
#    differs, so an unchanged file keeps its timestamp and needs no reload.
reload=0
while IFS= read -r -d '' src; do
  dest="/etc/${src#"$here/etc/"}"
  if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
    report unchanged "$dest"
  else
    install -D -m 0644 -o root -g root "$src" "$dest"
    report changed "$dest"
    reload=1
  fi
done < <(find "$here/etc" -type f -print0 | sort -z)

# 2. Reload systemd only when a unit file changed
if [ "$reload" -eq 1 ]; then
  systemctl daemon-reload
  report changed "systemd reloaded"
else
  report unchanged "systemd reload not needed"
fi

# 3. Enable the mount units for remote-fs.target (doesn't start them)
for unit in "${mounts[@]}"; do
  if [ "$(systemctl is-enabled "$unit" 2>/dev/null || true)" = enabled ]; then
    report unchanged "$unit enabled"
  else
    systemctl enable --quiet "$unit"
    report changed "$unit enabled"
  fi
done

# Read-only check: an fstab line for the same mountpoint makes systemd
# generate a second definition of the mount. The script never edits fstab;
# remove the line by hand (runbook: "Switching from fstab to the units").
for unit in "${mounts[@]}"; do
  where="$(sed -n 's/^Where=//p' "$here/etc/systemd/system/$unit")"
  if awk -v w="$where" '$1 !~ /^#/ && $2 == w { found = 1 } END { exit !found }' /etc/fstab; then
    report warning "/etc/fstab still has a line for $where: remove it by hand (see docs/docker-host-nfs.md)"
  fi
done
