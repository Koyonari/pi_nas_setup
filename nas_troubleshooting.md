# NAS Troubleshooting Guide
Raspberry Pi 5 + Radxa Penta SATA HAT + ZFS RAIDZ1

---

## Setup Overview
- **Pool**: `store` (RAIDZ1, 4x 1TB SATA SSDs)
- **Mount**: `/store`
- **Directories**: `/store/data/{admin,backups,books,media,movies,music,projects,school}`, `/store/data/media/{certificates,general,mobile,pets,trips}`, `/store/compose/`
- **Services**: PhotoPrism (port 2342, Podman), Navidrome (port 4533, Docker via OMV Compose)
- **Snapshots**: Sanoid (hourly/daily/monthly)

---

## Problem 1: ZFS Pool Labels Not Persisting After Reboot

### Symptom
- `zpool create` succeeds and pool shows ONLINE
- `zdb -l /dev/sdX1` shows `failed to unpack label 0-3`
- After reboot, pool is gone — `zpool import` finds nothing
- `zpool get guid` returns a different GUID than what `zdb -l` shows on disk

### Root Cause
These SSDs (SSD 1TB, firmware V8301c70) require a **DISCARD/TRIM command** before sectors can be overwritten. ZFS never issues DISCARD before writing pool labels, so all label writes silently fail. The drive acknowledges the write but discards the data.

**How it was diagnosed:**
- Raw `dd` writes to `/dev/sda1` showed old data on readback
- `mkfs.ext4` worked because it runs `blkdiscard` internally before writing
- Manually running `blkdiscard -f /dev/sdX1` then doing a raw `dd` write succeeded
- ext4 writes survived reboot; raw block device writes did not

### Fix
Before creating the ZFS pool, DISCARD all drives:

```bash
# Stop ZFS services and unload module
sudo systemctl stop zfs-zed zfs-mount zfs-import-cache zfs-import-scan zfs-import-store
sudo modprobe -r zfs zunicode zavl icp zlua spl

# Discard all drives (forces SSD to accept writes)
sudo blkdiscard -f /dev/sda
sudo blkdiscard -f /dev/sdb
sudo blkdiscard -f /dev/sdc
sudo blkdiscard -f /dev/sdd

# Wipe partition tables
sudo wipefs -a /dev/sda /dev/sdb /dev/sdc /dev/sdd

# Reload ZFS
sudo modprobe zfs

# Recreate pool using by-id paths
sudo zpool create -o ashift=9 \
  -O atime=off -O compression=lz4 -O xattr=sa \
  -m /store store raidz1 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737107 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF69D120817483313 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF6A4120817405910 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737102

# Verify labels are on disk
sudo zdb -l /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737107-part1 | grep -E 'name|guid'
```

### Drive by-id mapping
| Device | by-id |
|--------|-------|
| sda | ata-SSD_1TB_F94CF71C12081737107 |
| sdb | ata-SSD_1TB_F94CF69D120817483313 |
| sdc | ata-SSD_1TB_F94CF6A4120817405910 |
| sdd | ata-SSD_1TB_F94CF71C12081737102 |

---

## Problem 2: ZFS Pool Not Importing After Reboot

### Symptom
Pool exists on disk but doesn't auto-mount on boot.

### Check
```bash
sudo systemctl status zfs-import-store.service
sudo journalctl -u zfs-import-store.service -n 20
```

### Fix
The service at `/etc/systemd/system/zfs-import-store.service` must import `store` (not `nas`).
The override at `/etc/systemd/system/zfs-import-store.service.d/override.conf` should contain:

```ini
[Service]
ExecStart=
ExecStart=/bin/bash -c 'zpool import -c /etc/zfs/zpool.cache -f store 2>/dev/null || for i in 1 2 3 4 5 6 7 8 9 10; do zpool import -f store 2>/dev/null && exit 0; sleep 5; done; exit 1'
```

Also refresh the cache:
```bash
sudo zpool set cachefile=/etc/zfs/zpool.cache store
```

---

## Problem 3: PhotoPrism Containers Fail to Start

### Symptom
```
Error: statfs /store/data/media: no such file or directory
Error: statfs /store/compose/photoprism/db: no such file or directory
```

### Fix
Create the missing directories:
```bash
sudo mkdir -p /store/data/media
sudo mkdir -p /store/compose/photoprism/db
sudo chown -R veganano:users /store/data/media
sudo chown -R veganano:users /store/compose/photoprism
sudo chmod -R 775 /store/data/media /store/compose/photoprism
sudo systemctl restart container-photoprism-app.service container-photoprism-db.service
```

### Check PhotoPrism status
```bash
sudo podman ps -a
sudo journalctl -u container-photoprism-app.service -n 30
sudo journalctl -u container-photoprism-db.service -n 30
```

---

## Problem 4: OMV Compose Stack Won't Start (missing .yml or .env)

### Symptom
OMV Compose shows error about missing `/store/compose/<name>/<name>.yml` or `<name>.env`.

### Cause
OMV's compose plugin uses `<stackname>.yml` (not `docker-compose.yml`) and requires a `<stackname>.env` file alongside it. The pool recreation wiped these files.

### Fix
Re-save the stack from the OMV UI (Services → Compose → Files → select stack → Save/Up), or manually recreate the files. For Navidrome:

```bash
sudo tee /store/compose/navidrome/navidrome.yml > /dev/null << 'EOF'
version: "3"
services:
  navidrome:
    image: deluan/navidrome:latest
    restart: unless-stopped
    ports:
      - "4533:4533"
    environment:
      ND_SCANSCHEDULE: 1h
      ND_LOGLEVEL: info
      ND_BASEURL: ""
    volumes:
      - "./data:/data"
      - "/store/data/music:/music:ro"
EOF
sudo touch /store/compose/navidrome/navidrome.env
```

---

## Health Checks

### Quick status check (run after every reboot)
```bash
zpool status store
sudo podman ps -a | grep -v pause
sudo docker ps | grep navidrome
```

### Verify ZFS labels are on disk
```bash
sudo zdb -l /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737107-part1 | grep -E 'name|guid|version'
```

### Check for throttling (power issues)
```bash
vcgencmd get_throttled   # 0x0 = no throttling
```

### Manual snapshot
```bash
sudo sanoid --take-snapshots --verbose
zfs list -t snapshot
```

### List snapshots
```bash
zfs list -t snapshot -o name,creation,used
```

---

## Notes
- **Do NOT skip blkdiscard** if you ever need to recreate the pool. The SSDs silently discard writes without it.
- PhotoPrism runs via **Podman** (OMV plugin), Navidrome runs via **Docker** (OMV Compose). They are managed separately.
- PhotoPrism only shows folders that contain media files — empty folders won't appear until files are indexed.
- Sanoid snapshots fire every 15 minutes via systemd timer. Check with `sudo systemctl status sanoid.timer`.
- The `iommu=pt swiotlb=force` flags in `/boot/firmware/cmdline.txt` are ineffective on the RPi custom kernel and can be removed.
