# docker-host: NFS shares from truenas

**docker-host** mounts two **truenas** shares:

| Mountpoint    | truenas export     | Unit               | Used by |
|---------------|--------------------|--------------------|---------|
| `/mnt/data`   | `/mnt/main/data`   | `mnt-data.mount`   | Jellyfin, Navidrome, the arr services (Sonarr, Radarr, Lidarr, qBittorrent, slskd), MeTube |
| `/mnt/immich` | `/mnt/main/immich` | `mnt-immich.mount` | Immich |

The units live in [`hosts/docker-host/etc/systemd/system/`](../hosts/docker-host/etc/systemd/system/), with a comment explaining each option, next to a drop-in for Docker (`docker.service.d/wait-for-nfs.conf`). In short:

- They wait **up to 10 minutes** for **truenas** at boot, instead of systemd's default 90 s. On 2026-12-19, after two power cuts, **docker-host** booted faster than **truenas** and both mounts gave up for good.
- They are **`hard`** mounts. During a NAS outage, I/O waits and then carries on; with the old `soft,timeo=14`, writes failed with an I/O error after a few seconds.
- **Docker starts only once both shares are mounted.** If **truenas** is still down after the 10 minutes, Docker stays down until you start it by hand: see [NAS down at boot](#nas-down-at-boot). No **container** ever starts against the empty local folder under a mountpoint. While Docker is held back, **docker-host** shows as `HostDown`, because node-exporter runs in Docker.

`hosts/` is never deployed by CI. Merging only runs the `validate` checks: `systemd-analyze verify` on the units and the drop-in, a check that Docker waits for every mount unit, and `shellcheck`. Changes take effect when you run the install script by hand on **docker-host**:

```bash
git clone https://github.com/PZY-6/homelab.git ~/homelab   # first time; later: git -C ~/homelab pull
sudo ~/homelab/hosts/docker-host/install.sh
```

The script copies the unit files and the Docker drop-in into `/etc/systemd/system/` when they differ, reloads systemd if anything changed, and enables the mount units. It prints `changed` or `unchanged` for each step. It never edits `/etc/fstab` and never starts or stops Docker or the mounts. Running it again when nothing has changed prints only `unchanged`.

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
3. **Remove the two NFS lines from fstab by hand.** Keep a backup.
   ```bash
   sudo cp /etc/fstab /etc/fstab.bak-$(date +%F)
   sudoedit /etc/fstab
   ```
   Delete only the two lines starting with `192.168.1.200:` (`/mnt/data` and `/mnt/immich`). **Leave the `/` and `/boot` lines alone.** A mistake there can stop **docker-host** from booting. Then check:
   ```bash
   awk '$1 !~ /^#/ && $3 ~ /^nfs/' /etc/fstab   # prints nothing
   ```
4. **Run the install script.** On the first run everything is `changed`. If an fstab line for either share is still there, it stops without changing anything and says which one.
   ```bash
   sudo ~/homelab/hosts/docker-host/install.sh
   ```
5. **Start the mounts.**
   ```bash
   sudo systemctl start mnt-data.mount mnt-immich.mount
   ```
6. **Start Docker.** **Containers** with a restart policy come back by themselves.
   ```bash
   sudo systemctl start docker.service
   ```
7. **Verify.**
   ```bash
   findmnt -t nfs,nfs4 -o TARGET,SOURCE,OPTIONS   # both shares, "hard", no "soft", no "timeo=14"
   systemctl is-enabled mnt-data.mount mnt-immich.mount   # enabled, enabled
   systemctl show docker -p Requires -p After | grep -o 'mnt-[a-z]*\.mount' | sort | uniq -c   # 2 mnt-data.mount, 2 mnt-immich.mount (Requires and After)
   awk '$1 !~ /^#/ && $3 ~ /^nfs/' /etc/fstab     # prints nothing
   docker ps --format 'table {{.Names}}\t{{.Status}}'      # everything Up, nothing restarting
   sudo ~/homelab/hosts/docker-host/install.sh    # every line "unchanged"
   ```
   Open every **service** and check that its library is there. `/mnt/data` no longer shows `noexec,nosuid,nodev`: those came from the dropped `user` option.
8. **Reboot test**, with **truenas** up: `sudo reboot`, then repeat step 7.
9. **NAS-down boot test** (optional, all **services** are down for about 15 minutes): stop the NFS service on **truenas**, then `sudo reboot` **docker-host**. For 10 minutes the mounts show `activating (mounting)` and Docker doesn't start; after that both mounts are `failed` and Docker is down. Then start NFS on **truenas** and follow [NAS down at boot](#nas-down-at-boot).

**Rolling back:** stop Docker, unmount both shares, `sudo systemctl disable mnt-data.mount mnt-immich.mount`, remove both unit files and `docker.service.d/wait-for-nfs.conf` from `/etc/systemd/system/`, restore `/etc/fstab` from the backup, run `sudo systemctl daemon-reload`, then `sudo mount -a` and start Docker.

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

**What you see.** `HostDown` for **docker-host** and every **service** down, but SSH to **docker-host** works. Start here:

```bash
systemctl status docker mnt-data.mount mnt-immich.mount
```

- **Mounts `activating (mounting)`, Docker `inactive`:** the shares are still waiting for **truenas** (up to 10 minutes after boot), and Docker waits for them: `systemctl list-jobs` shows Docker's start job `waiting`. Bring **truenas** up; if it answers in time, everything comes up by itself.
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

Whatever they wrote in the meantime stays on **docker-host**'s disk, hidden under the mountpoint. Don't delete it blind: look at it first with the share unmounted.
