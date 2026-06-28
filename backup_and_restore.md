# Backup & Restore Guide
ZFS Sanoid Snapshots + Manual Restore Procedures

---

## How Backups Work

**Sanoid** automatically takes ZFS snapshots on a schedule:
- Every hour (keeps 21)
- Every day (keeps 3)
- Every month (keeps 6)

Snapshots are instant and space-efficient — they only store what changed since the last snapshot. They live on the pool itself at `/store/.zfs/snapshot/`.

---

## Listing Snapshots

```bash
# All snapshots
zfs list -t snapshot -o name,creation,used

# Snapshots for the store pool only
zfs list -t snapshot store
```

---

## Restoring Individual Files from a Snapshot

Snapshots are accessible as read-only directories:

```bash
ls /store/.zfs/snapshot/
# e.g. autosnap_2026-06-21_00:39:45_hourly

# Browse and copy files out
ls /store/.zfs/snapshot/autosnap_2026-06-21_00:39:45_hourly/data/
cp /store/.zfs/snapshot/autosnap_2026-06-21_00:39:45_hourly/data/media/pets/photo.jpg /store/data/media/pets/
```

---

## Rolling Back the Entire Pool to a Snapshot

**Warning: this destroys all changes made after the snapshot.**

```bash
# List snapshots to find the one you want
zfs list -t snapshot store

# Roll back (add -r to also rollback child datasets)
sudo zfs rollback store@autosnap_2026-06-21_00:39:45_hourly
```

If the snapshot is not the most recent, you must destroy newer snapshots first or use `-r`:
```bash
sudo zfs rollback -r store@autosnap_2026-06-21_00:39:45_hourly
```

---

## Taking a Manual Snapshot

```bash
sudo sanoid --take-snapshots --verbose
```

Or directly with ZFS:
```bash
sudo zfs snapshot store@manual_$(date +%Y-%m-%d_%H%M%S)
```

---

## Backing Up to External Drive (Syncoid)

Syncoid sends ZFS snapshots to an external drive over SSH or directly.

### First-time full backup to external USB drive

```bash
# Identify the external drive
lsblk

# Create a ZFS pool on the external drive (one-time)
sudo zpool create backup /dev/sde   # adjust device

# Send the full store pool to backup pool
sudo syncoid store backup/store
```

### Incremental backup (run regularly)

```bash
sudo syncoid store backup/store
```

Syncoid automatically finds the latest common snapshot and sends only the diff.

### Restore from external backup pool

```bash
# Import the backup pool (read-only)
sudo zpool import -o readonly=on backup

# List what's available
zfs list -t snapshot backup/store

# Restore specific files
cp /backup/store/.zfs/snapshot/<name>/data/media/pets/photo.jpg /store/data/media/pets/

# Or restore the entire pool
sudo syncoid backup/store store

# Export when done
sudo zpool export backup
```

---

## Restoring Navidrome Database

The Navidrome database lives at `/store/compose/navidrome/data/navidrome.db`.

### From ZFS snapshot

```bash
sudo systemctl stop navidrome-navidrome-1   # or stop via OMV UI
cp /store/.zfs/snapshot/<snapshot>/compose/navidrome/data/navidrome.db \
   /store/compose/navidrome/data/navidrome.db
# Restart via OMV Compose UI
```

### From manual backup

```bash
cp /path/to/backup/navidrome.db /store/compose/navidrome/data/navidrome.db
```

---

## Restoring PhotoPrism Data

PhotoPrism's database and thumbnails live at `/store/compose/photoprism/`.

### From ZFS snapshot

```bash
# Stop PhotoPrism
sudo systemctl stop container-photoprism-app.service container-photoprism-db.service

# Restore
cp -r /store/.zfs/snapshot/<snapshot>/compose/photoprism/ /store/compose/

# Restart
sudo systemctl start container-photoprism-db.service
sudo systemctl start container-photoprism-app.service
```

If only the MariaDB data needs restoring:
```bash
sudo systemctl stop container-photoprism-app.service container-photoprism-db.service
cp -r /store/.zfs/snapshot/<snapshot>/compose/photoprism/db/ /store/compose/photoprism/db/
sudo systemctl start container-photoprism-db.service container-photoprism-app.service
```

---

## Copying Files from External 4TB HDD

```bash
# Plug in the drive and identify it
lsblk

# Mount it
sudo mkdir -p /mnt/external
sudo mount /dev/sde1 /mnt/external   # adjust partition

# Copy files (rsync preserves timestamps and shows progress)
rsync -av --progress /mnt/external/Photos/ /store/data/media/
rsync -av --progress /mnt/external/Music/ /store/data/music/

# Unmount when done
sudo umount /mnt/external
```

After copying, trigger a PhotoPrism index scan:
**PhotoPrism UI → Library → Index**

---

## Disaster Recovery — Full Pool Rebuild

If the pool is completely lost, see `NAS_TROUBLESHOOTING.md` Problem 1.

**Critical reminder**: run `sudo blkdiscard -f` on all four drives before `zpool create`, or labels will not persist.

After rebuilding the pool and recreating the directory structure, restore data from the external backup drive using syncoid (see above).

---

## Snapshot Cleanup (Manual)

Sanoid prunes automatically, but to manually delete a snapshot:
```bash
sudo zfs destroy store@autosnap_2026-06-21_00:39:45_hourly
```

Delete all snapshots matching a pattern:
```bash
zfs list -t snapshot -o name | grep autosnap_2026-06-21 | xargs -n1 sudo zfs destroy
```
