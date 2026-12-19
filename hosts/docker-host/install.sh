#!/usr/bin/env bash
# Applies docker-host's host config from Git. Run by hand on docker-host:
#
#   sudo hosts/docker-host/install.sh
#
# Idempotent: safe to run any number of times, and it reports every step as
# "changed" or "unchanged", or for a mountpoint it can't lock, "skipped"
# (mounted) or "refused". It installs the units and drop-ins (such as
# docker.service.d/, which makes Docker wait for the shares), only enables
# the mount units, and locks the bare mountpoint folders. It never edits
# /etc/fstab and never starts, stops or restarts Docker or the mounts: the
# runbook (docs/docker-host-nfs.md) does that. It never removes files or
# folders either: a unit or drop-in deleted from the repo stays installed
# until removed by hand, and a mountpoint with something in it is left alone.
set -euo pipefail

host_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
units_dir="$host_dir/etc/systemd/system"

report() { printf '%-9s %s\n' "$1" "$2"; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

# Every mount unit in the repo gets enabled, and its mountpoint (Where=)
# checked against fstab and locked
mounts=()
wheres=()
for unit in "$units_dir"/*.mount; do
  [ -e "$unit" ] || continue
  mounts+=("$(basename "$unit")")
  wheres+=("$(sed -n 's/^Where=//p' "$unit")")
done

# 0. Refuse while fstab still defines one of these mountpoints (read-only:
#    the line is removed by hand, see the runbook's "Switching from fstab to
#    the units"). Otherwise fstab and the unit would both define the mount.
leftover=0
for where in "${wheres[@]}"; do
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

# 4. Lock each bare mountpoint folder (chattr +i, immutable) while its share
#    isn't mounted. Nothing can then create files or folders in it, so a
#    container started without its share (a manual `docker compose up`,
#    anything bypassing Docker's wait for the mounts) fails loudly instead of
#    writing downloads or media to docker-host's own disk. Mounting the share
#    on top still works, and the share itself is unaffected: the flag is on
#    the local folder underneath.
#    - mounted: skipped with a warning. The folder underneath can't be
#      checked or locked while the share is on top (chattr would hit the
#      share); run again with the share unmounted to lock it (see runbook).
#    - not empty: refused. Whatever is in there was written while the share
#      was missing and is looked at by hand, never deleted by this script.
#    - not a folder (a file, or a symlink, even a dangling one): refused.
#    - missing: created empty, then locked (systemd would otherwise create it
#      unlocked when mounting).
#    Unlike step 0, a refusal here comes after steps 1-3 have been applied:
#    they're idempotent, so a rerun once the folder is fixed carries on.
#    "Mounted" is read from /proc/self/mountinfo rather than by stat'ing the
#    folder, which would hang on a hard mount while truenas is down.
refused=0
refuse() {
  echo "$2" >&2
  report refused "$1 locked"
  refused=1
}
for where in "${wheres[@]}"; do
  if awk -v w="$where" '$5 == w { found = 1 } END { exit !found }' /proc/self/mountinfo; then
    echo "warning: $where is mounted, so the folder underneath can't be checked or locked. If it has never been locked, unmount it and run again (see docs/docker-host-nfs.md)" >&2
    report skipped "$where locked"
    continue
  fi
  if [ -L "$where" ] || { [ -e "$where" ] && [ ! -d "$where" ]; }; then
    refuse "$where" "$where is not a folder: fix it by hand (see docs/docker-host-nfs.md)"
    continue
  fi
  if [ ! -e "$where" ]; then
    install -d -m 0755 -o root -g root "$where"
    report changed "$where created"
  fi
  if [ -n "$(find "$where" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    refuse "$where" "$where is not mounted but not empty: something wrote to docker-host's own disk. Look at it and clear it by hand, never with rm -rf (see docs/docker-host-nfs.md)"
    continue
  fi
  flags="$(lsattr -d "$where" | awk '{ print $1 }')"
  case "$flags" in
    *i*) report unchanged "$where locked" ;;
    *)
      chattr +i "$where"
      report changed "$where locked"
      ;;
  esac
done
[ "$refused" -eq 0 ] || exit 1
