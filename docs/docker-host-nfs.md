# docker-host: NFS shares from truenas

**docker-host** mounts two **truenas** shares:

| Mountpoint    | truenas export     | Unit               | Used by |
|---------------|--------------------|--------------------|---------|
| `/mnt/data`   | `/mnt/main/data`   | `mnt-data.mount`   | Jellyfin, Navidrome, the arr services (Sonarr, Radarr, Lidarr, qBittorrent, slskd), MeTube |
| `/mnt/immich` | `/mnt/main/immich` | `mnt-immich.mount` | Immich |

The units live in [`hosts/docker-host/etc/systemd/system/`](../hosts/docker-host/etc/systemd/system/), next to a drop-in for Docker (`docker.service.d/wait-for-nfs.conf`). [Why these options](#why-these-options) explains each setting. In short:

- They wait **up to 10 minutes** for **truenas** at boot, instead of systemd's default 90 s. On 2026-12-19, after two power cuts, **docker-host** booted faster than **truenas** and both mounts gave up for good.
- They are **`hard`** mounts. During a NAS outage, I/O waits and then carries on; with the old `soft,timeo=14`, writes failed with an I/O error after a few seconds.
- **Docker starts only once both shares are mounted.** If **truenas** is still down after the 10 minutes, Docker stays down until you start it by hand: see [NAS down at boot](#nas-down-at-boot). No **container** ever starts against the empty local folder under a mountpoint. While Docker is held back, **docker-host** shows as `HostDown`, because node-exporter runs in Docker.
- **The bare mountpoint folders are locked** (immutable, `chattr +i`). While a share isn't mounted, nothing can create files or folders in its mountpoint, so anything that bypasses Docker's wait (a manual `docker compose up`, a stray tool) fails with "Operation not permitted" instead of writing downloads or media to **docker-host**'s own disk. The share mounted on top is unaffected.

`hosts/` is never deployed by CI. Merging only runs the `validate` checks: `systemd-analyze verify` on the units and the drop-in, a check that Docker waits for every mount unit, and `shellcheck`. Changes take effect when you run the install script by hand on **docker-host**:

```bash
git clone https://github.com/PZY-6/homelab.git ~/homelab   # first time; later: git -C ~/homelab pull
sudo ~/homelab/hosts/docker-host/install.sh
```

The script copies the unit files and the Docker drop-in into `/etc/systemd/system/` when they differ, reloads systemd if anything changed, enables the mount units, and locks each mountpoint folder:

- **unmounted and empty:** locked (`unchanged` if it already is);
- **mounted:** `skipped`, with a warning: the folder underneath can't be checked or locked while the share is on top. That's expected on every run once the mountpoints have been locked. If they never were, see [Locking the mountpoints](#locking-the-mountpoints);
- **unmounted and not empty:** `refused`, and the script exits with an error. Something wrote to **docker-host**'s own disk: see [Docker started before its shares](#docker-started-before-its-shares). The script never deletes anything.

It prints `changed`, `unchanged`, `skipped` or `refused` for each step. It never edits `/etc/fstab` and never starts or stops Docker or the mounts. Running it again when nothing has changed prints only `unchanged` (and the `skipped` warnings while the shares are mounted).

## Why these options

Read this before "simplifying" the units: most of these settings are what keeps the 2026-12-19 failure from happening again.

**Mount units** (`mnt-data.mount`, `mnt-immich.mount`). They replace the old fstab lines. systemd requires the unit name to match the mountpoint (`/mnt/data` → `mnt-data.mount`).

| Setting | Why |
|---|---|
| `Wants=`/`After=network-online.target` | Mount only once the network is up. `_netdev` implies this too; it's spelled out so it's visible. It isn't enough after a power cut, since **truenas** may still be booting: `retry` and `TimeoutSec` cover that. |
| `What=192.168.1.200:…` | **truenas** by its LAN address, as the machines already use it. |
| `rw` | **Services** write media, downloads, photo uploads, thumbnails and DB dumps here. |
| `hard` | During a NAS outage, I/O waits until **truenas** is back, then carries on. The old `soft,timeo=14` returned an I/O error after a few seconds and could leave half-written downloads, imports and uploads. |
| `_netdev` | A network mount (`Type=nfs` implies it): ordered after `network-online.target` and `remote-fs-pre.target`. |
| `nofail` | Boot (`remote-fs.target`) doesn't wait for or fail on the mount: it isn't ordered before `remote-fs.target`. Whatever needs the share depends on it itself (Docker: the drop-in below). |
| `retry=10` | mount.nfs keeps retrying for 10 minutes, matching `TimeoutSec`. Its default is 2 minutes, which ends before **truenas** has finished booting. |
| `TimeoutSec=10min` | Wait up to 10 minutes for **truenas** instead of systemd's default 90 s, which gave up while **truenas** was still booting. It also bounds unmounting: with **truenas** down, a shutdown of **docker-host** can wait up to 10 minutes on a `hard` mount. |
| `WantedBy=remote-fs.target` | Mounted at every boot, like the old fstab lines (with `nofail`: wanted, not required). |

Dropped on purpose: `soft` and `timeo=14` (see `hard`), `user` (it implied `noexec,nosuid,nodev` and let non-root users unmount), `intr` (ignored since Linux 2.6.25).

CI checks the units with `systemd-analyze verify`, but `Options=` is passed to mount.nfs as-is: a typo there only shows when mounting.

**Docker drop-in** (`docker.service.d/wait-for-nfs.conf`). **Containers** bind-mount folders under `/mnt`. If Docker starts before a share is mounted, they get the empty local folder and keep using it even after the share mounts on top, writing to **docker-host**'s own disk. `RequiresMountsFor=/mnt/data /mnt/immich` adds `Requires=` and `After=` on both mount units:

- At boot Docker waits for both mounts, up to their `TimeoutSec`. If either fails, Docker's start job fails (`Dependency failed for docker.service`) and the unit stays `inactive`, not `failed`: it never ran, so `Restart=always` doesn't apply. Nothing retries: a NAS still down after 10 minutes needs a human ([NAS down at boot](#nas-down-at-boot)).
- At shutdown Docker stops before the shares are unmounted. Stopping or restarting a mount by hand stops or restarts Docker too.
- `docker.socket` keeps listening: any `docker` client (a command, a deploy) starts Docker, and with it both mounts again.
- Accepted consequence: node-exporter runs in Docker, so while Docker is held back **docker-host** shows as `HostDown`, even though it's up and SSH works.

CI checks that every mount unit's `Where=` is listed in `RequiresMountsFor=`, so a new share can't be added without Docker waiting for it.

**Install script** (`install.sh`).

- **fstab:** it refuses to run while fstab still defines one of the mountpoints, since fstab and the unit would both define the mount. The line is removed by hand (see the switch below).
- **Never deletes anything:** a unit or drop-in deleted from the repo stays installed until removed by hand.
- **Locking:** `chattr +i` is set on the local folder underneath the mountpoint, so mounting on top still works and the share is unaffected.
  - A missing mountpoint is created and locked; systemd would otherwise create it unlocked when mounting.
  - "Mounted" is read from `/proc/self/mountinfo`, because `stat` on the folder hangs on a `hard` mount while **truenas** is down.
  - A `refused` comes after the units are installed and enabled. That's safe: those steps are idempotent, so a rerun once the folder is fixed carries on.

## Switching from fstab to the units (one time)

Until this has been done, the shares come from two NFS lines in `/etc/fstab`. All **services** using the shares are down for a few minutes during the switch. Make sure **truenas** is up first.

1. **Stop Docker.** Stopping the socket too keeps it from being started again on demand.
   ```bash
   sudo systemctl stop docker.socket docker.service
   ```
2. **Unmount both shares.**
   ```bash
   sudo umount /mnt/data /mnt/immich
   findmnt -t nfs,nfs4          # should print nothing
   ```
   If it says "target is busy", see what still uses the share with `sudo fuser -vm /mnt/data` and stop it. Don't use `umount -f` or `-l`.
3. **Remove the stray empty folders under the mountpoints.** The boots of 2026-12-19 left empty folders (about 40K) on **docker-host**'s own disk, hidden under `/mnt/data`. The install script won't lock a mountpoint with anything in it. Only do this with both shares unmounted (step 2 printed nothing): on a mounted share, it would remove real empty folders on **truenas**.
   ```bash
   # Each command first checks that neither share is mounted, and does nothing if one is
   unmounted() { ! findmnt /mnt/data >/dev/null && ! findmnt /mnt/immich >/dev/null || { echo "a share is still mounted: stop" >&2; return 1; }; }
   unmounted && sudo find /mnt/data /mnt/immich -mindepth 1 ! -type d   # prints nothing: no files, only folders
   unmounted && sudo find /mnt/data /mnt/immich -mindepth 1 -depth -type d -exec rmdir -v -- {} \;   # deepest first
   unmounted && sudo find /mnt/data /mnt/immich -mindepth 1             # prints nothing: both empty
   ```
   `rmdir` only removes empty folders, so it can't lose data. **Never use `rm -rf` under `/mnt`.** If `unmounted` says a share is still mounted, go back to step 2. If the first `find` lists files, or `rmdir` says "Directory not empty", stop: something wrote there while a share was missing. Look at it (see [Docker started before its shares](#docker-started-before-its-shares)) before going on.
4. **Remove the two NFS lines from fstab by hand.** Keep a backup.
   ```bash
   sudo cp /etc/fstab /etc/fstab.bak-$(date +%F)
   sudoedit /etc/fstab
   ```
   Delete only the two lines starting with `192.168.1.200:` (`/mnt/data` and `/mnt/immich`). **Leave the `/` and `/boot` lines alone.** A mistake there can stop **docker-host** from booting. Then check:
   ```bash
   awk '$1 !~ /^#/ && $3 ~ /^nfs/' /etc/fstab   # prints nothing
   ```
5. **Run the install script.** On the first run everything after the fstab check is `changed`, including `/mnt/data locked` and `/mnt/immich locked`. If an fstab line for either share is still there, it stops without changing anything and says which one. If a mountpoint isn't empty, it says `refused`: go back to step 3.
   ```bash
   sudo ~/homelab/hosts/docker-host/install.sh
   ```
   Check the lock while the shares are still unmounted:
   ```bash
   lsattr -d /mnt/data /mnt/immich          # an "i" in the flags of both
   sudo mkdir /mnt/data/lock-test           # fails: "Operation not permitted"
   ```
   If the `mkdir` succeeds, the folder isn't locked: `sudo rmdir /mnt/data/lock-test` and look at the script's output.
6. **Start the mounts.** They mount on top of the locked folders as usual.
   ```bash
   sudo systemctl start mnt-data.mount mnt-immich.mount
   ```
7. **Start Docker.** **Containers** with a restart policy come back by themselves.
   ```bash
   sudo systemctl start docker.service
   ```
8. **Verify.**
   ```bash
   findmnt -t nfs,nfs4 -o TARGET,SOURCE,OPTIONS   # both shares, "hard", no "soft", no "timeo=14"
   systemctl is-enabled mnt-data.mount mnt-immich.mount   # enabled, enabled
   systemctl show docker -p Requires -p After | grep -o 'mnt-[a-z]*\.mount' | sort | uniq -c   # 2 mnt-data.mount, 2 mnt-immich.mount (Requires and After)
   awk '$1 !~ /^#/ && $3 ~ /^nfs/' /etc/fstab     # prints nothing
   docker ps --format 'table {{.Names}}\t{{.Status}}'      # everything Up, nothing restarting
   sudo ~/homelab/hosts/docker-host/install.sh    # every line "unchanged", except "skipped" for both mountpoints (mounted)
   ```
   Open every **service** and check that its library is there and that it can write to it (for example, start a download or upload a photo). `/mnt/data` no longer shows `noexec,nosuid,nodev`: those came from the dropped `user` option.
9. **Reboot test**, with **truenas** up: `sudo reboot`, then repeat step 8. Both shares mount on top of the locked folders.
10. **NAS-down boot test** (optional, all **services** are down for about 15 minutes): stop the NFS service on **truenas**, then `sudo reboot` **docker-host**. For 10 minutes the mounts show `activating (mounting)` and Docker doesn't start; after that both mounts are `failed` and Docker is down. `sudo find /mnt/data /mnt/immich -mindepth 1` prints nothing: no folders appeared. Then start NFS on **truenas** and follow [NAS down at boot](#nas-down-at-boot).

**Rolling back:** stop Docker, unmount both shares, `sudo chattr -i /mnt/data /mnt/immich` (only while unmounted), `sudo systemctl disable mnt-data.mount mnt-immich.mount`, remove both unit files and `docker.service.d/wait-for-nfs.conf` from `/etc/systemd/system/`, restore `/etc/fstab` from the backup, run `sudo systemctl daemon-reload`, then `sudo mount -a` and start Docker.

## Locking the mountpoints

Do this once if the switch above was done before the install script locked the mountpoints (docker-host's was), and whenever the script says `refused` for one of them. A `skipped` on a normal run, with the shares mounted, needs nothing. All **services** using the shares are down for a few minutes. Make sure **truenas** is up first.

1. Stop Docker, then both mounts (see "target is busy" in step 2 of [the switch](#switching-from-fstab-to-the-units-one-time)).
   ```bash
   sudo systemctl stop docker.socket docker.service
   sudo systemctl stop mnt-data.mount mnt-immich.mount
   findmnt -t nfs,nfs4          # should print nothing
   ```
2. Remove the stray empty folders: step 3 of the switch, with its checks.
3. Run the install script and check the lock: step 5 of the switch. The fstab check passes, since the lines are gone already.
4. Start the mounts, then Docker, and verify: steps 6 to 8 of the switch.

## NAS down while docker-host is up

**What you see.** Because the shares are `hard` mounts, anything touching `/mnt/data` or `/mnt/immich` freezes instead of failing. Pages and playback hang, and so does `ls /mnt/data` (so don't run it in your only shell). The kernel log shows:

```bash
sudo journalctl -k -g 'nfs:' --since '-1h'
# nfs: server 192.168.1.200 not responding, still trying
```

**What to do:** bring **truenas** back, and leave **docker-host** alone in the meantime.

- **Don't restart frozen services**, Docker or **docker-host** while **truenas** is down or still booting. Stopping kills the waiting processes and throws away the writes they were about to finish, and the restarted **service** just freezes again on the same share. A reboot of **docker-host** can also wait up to 10 minutes to unmount the shares.
- Don't force-unmount (`umount -f` / `-l`) the shares, and don't stop or restart `mnt-data.mount` / `mnt-immich.mount`: Docker requires them, so that stops or restarts Docker and every **container** too.

Once **truenas** serves NFS again, the frozen I/O carries on where it stopped and the **services** recover by themselves. Check:

```bash
sudo journalctl -k -g 'nfs:' --since '-1h'
# nfs: server 192.168.1.200 OK
findmnt /mnt/data && findmnt /mnt/immich
docker ps --format 'table {{.Names}}\t{{.Status}}'
```

Then open each **service**. Only if one is still stuck after the NAS is back, restart that one with `docker compose restart` in its `/opt/stacks/<service>/` folder.

## NAS down at boot

**What you see.** `HostDown` for **docker-host** and every **service** down.

If SSH to **docker-host** doesn't answer, **docker-host** itself is down, not just Docker: check VM 100 on **chromebox4** in Proxmox. If SSH works, start here:

```bash
systemctl status docker mnt-data.mount mnt-immich.mount
```

- **Mounts `activating (mounting)`, Docker `inactive`:** the shares are still waiting for **truenas** (up to 10 minutes after boot), and Docker waits for them: `systemctl list-jobs` shows Docker's start job `waiting`. Boot hasn't finished either: `multi-user.target` waits for Docker, so `systemctl is-system-running` says `starting` (SSH is up anyway). Bring **truenas** up; if it answers in time, everything comes up by itself.
- **Mounts `failed`, Docker `inactive`** (not `failed`: it never ran) with `Dependency failed for docker.service` in its log: the 10 minutes ran out. Docker is held back on purpose and nothing retries: continue below.
- **Mounts `active (mounted)` and Docker `active (running)`:** the shares aren't the problem; look at the **services** themselves.

While Docker is held back, don't run `docker` commands, and don't merge stack or workflow changes to `main` (the deploy runs `docker` over SSH): the socket starts Docker on demand, which starts the mounts again and hangs for up to 10 minutes while **truenas** is down.

**Once truenas serves NFS again:**

1. **Check that truenas answers.**
   ```bash
   showmount -e 192.168.1.200   # lists /mnt/main/data and /mnt/main/immich
   ```
2. **Start both mounts, then Docker.** **Containers** with a restart policy come back by themselves.
   ```bash
   sudo systemctl start mnt-data.mount mnt-immich.mount
   findmnt /mnt/data && findmnt /mnt/immich
   sudo systemctl start docker.service
   docker ps --format 'table {{.Names}}\t{{.Status}}'   # everything Up, nothing restarting
   ```
3. Open every **service** and check that its library is there.

## Docker started before its shares

Before the Docker drop-in was installed, Docker didn't wait for the shares: after a boot where **truenas** was slow, Docker could start first. Its **containers** then bind-mounted the empty local folders and kept using them even after the shares mounted on top, writing to **docker-host**'s own disk. Some crash-loop, others look fine with an empty library.

Restarting only the crash-looping ones isn't enough: once `findmnt /mnt/data && findmnt /mnt/immich` shows both shares, restart **every container** with a bind mount under `/mnt`:

```bash
mnt_containers="$(docker ps -q | xargs -r docker inspect --format '{{.Name}}{{range .Mounts}} {{.Source}}{{end}}' | awk '/ \/mnt\//{print substr($1, 2)}')"
echo "$mnt_containers"            # check the list
[ -z "$mnt_containers" ] || docker restart $mnt_containers
```

Whatever they wrote in the meantime stays on **docker-host**'s disk, hidden under the mountpoint. Don't delete it blind: look at it first with the share unmounted. Until it's cleared, the install script refuses to lock that mountpoint. Copy anything worth keeping somewhere safe (it goes back onto the share once mounted), then clear the rest by hand: the files one at a time, each one checked first, then the empty folders with `rmdir`. Never `rm -rf` under `/mnt`. Then lock the mountpoint again: [Locking the mountpoints](#locking-the-mountpoints).

Once the mountpoints are locked, nothing can be written there any more: a **container** started before its share can't create anything in the mountpoint. It fails to start (when Docker has to create a missing bind-mount folder), or it starts with an empty `/mnt/...` folder and every write fails with "Operation not permitted". Either way, still restart it once the share is mounted, as above.
