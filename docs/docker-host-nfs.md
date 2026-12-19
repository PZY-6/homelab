# docker-host: NFS shares from truenas

**docker-host** mounts two **truenas** shares:

| Mountpoint    | truenas export     | Unit               | Used by |
|---------------|--------------------|--------------------|---------|
| `/mnt/data`   | `/mnt/main/data`   | `mnt-data.mount`   | Jellyfin, Navidrome, the arr services (Sonarr, Radarr, Lidarr, qBittorrent, slskd), MeTube |
| `/mnt/immich` | `/mnt/main/immich` | `mnt-immich.mount` | Immich |

The units live in [`hosts/docker-host/etc/systemd/system/`](../hosts/docker-host/etc/systemd/system/), with a comment explaining each option. In short:

- They wait **up to 10 minutes** for **truenas** at boot, instead of systemd's default 90 s. On 2026-12-19, after two power cuts, **docker-host** booted faster than **truenas** and both mounts gave up for good.
- They are **`hard`** mounts. During a NAS outage, I/O waits and then carries on; with the old `soft,timeo=14`, writes failed with an I/O error after a few seconds.

> **Until #39 lands, Docker doesn't wait for the shares.** After a boot where **truenas** was slow, Docker can start first. Its **containers** then bind-mount the empty local folders and keep using them even after the share mounts on top, so they write to **docker-host**'s own disk. After such a boot, restart every **container** that uses `/mnt` once `findmnt /mnt/data /mnt/immich` shows both shares.

`hosts/` is never deployed by CI. Merging only runs the `validate` checks (`systemd-analyze verify`, `shellcheck`). Changes take effect when you run the install script by hand on **docker-host**:

```bash
git clone https://github.com/PZY-6/homelab.git ~/homelab   # first time; later: git -C ~/homelab pull
sudo ~/homelab/hosts/docker-host/install.sh
```

The script copies the unit files into `/etc/systemd/system/` when they differ, reloads systemd if anything changed, and enables the mount units. It prints `changed` or `unchanged` for each step. It never edits `/etc/fstab` and never starts or stops Docker or the mounts. Running it again when nothing has changed prints only `unchanged`.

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
   awk '$1 !~ /^#/ && $3 ~ /^nfs/' /etc/fstab     # prints nothing
   docker ps --format 'table {{.Names}}\t{{.Status}}'      # everything Up, nothing restarting
   sudo ~/homelab/hosts/docker-host/install.sh    # every line "unchanged"
   ```
   Open every **service** and check that its library is there. `/mnt/data` no longer shows `noexec,nosuid,nodev`: those came from the dropped `user` option.
8. **Reboot test**, with **truenas** up: `sudo reboot`, then repeat step 7.

**Rolling back:** stop Docker, unmount both shares, `sudo systemctl disable mnt-data.mount mnt-immich.mount`, remove both files from `/etc/systemd/system/`, restore `/etc/fstab` from the backup, run `sudo systemctl daemon-reload`, then `sudo mount -a` and start Docker.

## NAS down while docker-host is up

**What you see.** Because the shares are `hard` mounts, anything touching `/mnt/data` or `/mnt/immich` freezes instead of failing. Pages and playback hang, and so does `ls /mnt/data` (so don't run it in your only shell). The kernel log shows:

```bash
sudo journalctl -k -g 'nfs:' --since '-1h'
# nfs: server 192.168.1.200 not responding, still trying
```

**What to do:** bring **truenas** back, and leave **docker-host** alone in the meantime.

- **Don't restart frozen services**, Docker or **docker-host** while **truenas** is down or still booting. Stopping kills the waiting processes and throws away the writes they were about to finish, and the restarted **service** just freezes again on the same share. A reboot of **docker-host** can also wait up to 10 minutes to unmount the shares.
- Don't force-unmount (`umount -f` / `-l`) the shares.

Once **truenas** serves NFS again, the frozen I/O carries on where it stopped and the **services** recover by themselves. Check:

```bash
sudo journalctl -k -g 'nfs:' --since '-1h'
# nfs: server 192.168.1.200 OK
findmnt /mnt/data && findmnt /mnt/immich
docker ps --format 'table {{.Names}}\t{{.Status}}'
```

Then open each **service**. Only if one is still stuck after the NAS is back, restart that one with `docker compose restart` in its `/opt/stacks/<service>/` folder.
