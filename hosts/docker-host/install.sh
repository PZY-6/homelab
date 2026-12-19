#!/usr/bin/env bash
# Applies docker-host's host config from Git. Run by hand on docker-host:
#
#   sudo hosts/docker-host/install.sh
#
# Idempotent: safe to run any number of times, and it reports every step as
# "changed" or "unchanged". It installs the units and drop-ins (such as
# docker.service.d/, which makes Docker wait for the shares) and enables the
# mount units only. It never edits /etc/fstab and never starts, stops or
# restarts Docker or the mounts: the runbook (docs/docker-host-nfs.md) does
# that. It never removes files either: a unit or drop-in deleted from the
# repo stays installed until removed by hand.
set -euo pipefail

host_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
units_dir="$host_dir/etc/systemd/system"

report() { printf '%-9s %s\n' "$1" "$2"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

# Every mount unit in the repo gets enabled
mounts=()
for unit in "$units_dir"/*.mount; do
  [ -e "$unit" ] && mounts+=("$(basename "$unit")")
done

# 0. Refuse while fstab still defines one of these mountpoints (read-only:
#    the line is removed by hand, see the runbook's "Switching from fstab to
#    the units"). Otherwise fstab and the unit would both define the mount.
leftover=0
for unit in "${mounts[@]}"; do
  where="$(sed -n 's/^Where=//p' "$units_dir/$unit")"
  if awk -v w="$where" '$1 !~ /^#/ && $2 == w { found = 1 } END { exit !found }' /etc/fstab; then
    echo "/etc/fstab still has a line for $where: remove it by hand first (see docs/docker-host-nfs.md)" >&2
    leftover=1
  fi
done
[ "$leftover" -eq 0 ] || exit 1

# 1. Copy every file under etc/ (units and drop-ins) to the same path under
#    /etc, creating directories as needed, only when it differs, so an
#    unchanged file keeps its timestamp and needs no reload.
reload=0
while IFS= read -r -d '' src; do
  dest="/etc/${src#"$host_dir/etc/"}"
  if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
    report unchanged "$dest"
  else
    install -D -m 0644 -o root -g root "$src" "$dest"
    report changed "$dest"
    reload=1
  fi
done < <(find "$host_dir/etc" -type f -print0 | sort -z)

# 2. Reload systemd only when a unit or drop-in changed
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
