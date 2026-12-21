#!/usr/bin/env bash
# Applies docker-host's host config from Git: sudo hosts/docker-host/install.sh
# What it does and doesn't do: docs/docker-host-nfs.md
set -euo pipefail

host_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
units_dir="$host_dir/etc/systemd/system"

report() { printf '%-9s %s\n' "$1" "$2"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

mount_units=()
mountpoints=()
for unit in "$units_dir"/*.mount; do
  [ -e "$unit" ] || continue
  mount_units+=("$(basename "$unit")")
  mountpoints+=("$(sed -n 's/^Where=//p' "$unit")")
done

# 0. Refuse while fstab still defines one of the mountpoints
leftover=0
for mountpoint in "${mountpoints[@]}"; do
  if awk -v w="$mountpoint" '$1 !~ /^#/ && $2 == w { found = 1 } END { exit !found }' /etc/fstab; then
    echo "/etc/fstab still has a line for $mountpoint: remove it by hand first (see docs/docker-host-nfs.md)" >&2
    leftover=1
  fi
done
[ "$leftover" -eq 0 ] || exit 1
report unchanged "/etc/fstab has no line for the mountpoints"

# 1. Copy units and drop-ins to /etc only when they differ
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

# 2. Reload systemd
if [ "$reload" -eq 1 ]; then
  systemctl daemon-reload
  report changed "systemd reloaded"
else
  report unchanged "systemd reload not needed"
fi

# 3. Enable the mount units
for unit in "${mount_units[@]}"; do
  if [ "$(systemctl is-enabled "$unit" 2>/dev/null || true)" = enabled ]; then
    report unchanged "$unit enabled"
  else
    systemctl enable --quiet "$unit"
    report changed "$unit enabled"
  fi
done

# 4. Lock each unmounted, empty mountpoint folder (chattr +i)
refused=0
refuse() {
  echo "$2" >&2
  report refused "$1 locked"
  refused=1
}
for mountpoint in "${mountpoints[@]}"; do
  # mountinfo, not stat: stat hangs on a hard mount while truenas is down
  if awk -v w="$mountpoint" '$5 == w { found = 1 } END { exit !found }' /proc/self/mountinfo; then
    echo "warning: $mountpoint is mounted, so the folder underneath can't be checked or locked. If it has never been locked, unmount it and run again (see docs/docker-host-nfs.md)" >&2
    report skipped "$mountpoint locked"
    continue
  fi
  if [ -L "$mountpoint" ] || { [ -e "$mountpoint" ] && [ ! -d "$mountpoint" ]; }; then
    refuse "$mountpoint" "$mountpoint is not a folder: fix it by hand (see docs/docker-host-nfs.md)"
    continue
  fi
  # Created here so it's locked; systemd would create it unlocked when mounting
  if [ ! -e "$mountpoint" ]; then
    install -d -m 0755 -o root -g root "$mountpoint"
    report changed "$mountpoint created"
  fi
  if [ -n "$(find "$mountpoint" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    refuse "$mountpoint" "$mountpoint is not mounted but not empty: something wrote to docker-host's own disk. Look at it and clear it by hand, never with rm -rf (see docs/docker-host-nfs.md)"
    continue
  fi
  flags="$(lsattr -d "$mountpoint" | awk '{ print $1 }')"
  case "$flags" in
    *i*) report unchanged "$mountpoint locked" ;;
    *)
      chattr +i "$mountpoint"
      report changed "$mountpoint locked"
      ;;
  esac
done
[ "$refused" -eq 0 ] || exit 1
