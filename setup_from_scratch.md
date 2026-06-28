# NAS Setup From Scratch
Raspberry Pi 5 + Radxa Penta SATA HAT + ZFS RAIDZ1

---

## Hardware
- Raspberry Pi 5 (4GB or 8GB)
- Radxa Penta SATA HAT (JMB585 PCIe-SATA bridge)
- 4x 1TB SATA SSDs
- 12V 3A barrel jack PSU for HAT (drives)
- 27W (5V/5A) USB-C PSU for Pi

---

## 1. OS & OMV

Install Raspberry Pi OS Lite (64-bit), then install OpenMediaVault:

```bash
wget -O - https://github.com/OpenMediaVault-Plugin-Developers/installScript/raw/master/install | sudo bash
```

Enable PCIe Gen 3 for the SATA HAT in `/boot/firmware/config.txt`:
```
dtparam=pciex1
dtparam=pciex1_gen=3
```

Reboot and verify drives appear:
```bash
lsblk
```

---

## 2. Install ZFS

```bash
sudo apt update
sudo apt install -y zfsutils-linux zfs-dkms hdparm
```

---

## 3. Install Sanoid

```bash
sudo apt install -y sanoid
```

Create `/etc/sanoid/sanoid.conf`:
```ini
[store]
use_template = production
recursive = yes

[template_production]
frequently = 0
hourly = 21
daily = 3
monthly = 6
yearly = 0
autosnap = yes
autoprune = yes
```

---

## 4. CRITICAL — Discard All Drives Before Pool Creation

**These SSDs silently discard writes without a TRIM/DISCARD command first.**
**Skip this step and ZFS labels will not persist through reboots.**

```bash
# Unload ZFS first (if loaded)
sudo systemctl stop zfs-zed zfs-mount zfs-import-cache zfs-import-scan 2>/dev/null
sudo modprobe -r zfs zunicode zavl icp zlua spl 2>/dev/null

# Discard all four drives
sudo blkdiscard -f /dev/sda
sudo blkdiscard -f /dev/sdb
sudo blkdiscard -f /dev/sdc
sudo blkdiscard -f /dev/sdd

# Wipe partition tables
sudo wipefs -a /dev/sda /dev/sdb /dev/sdc /dev/sdd

# Reload ZFS
sudo modprobe zfs
```

---

## 5. Create ZFS Pool

```bash
sudo zpool create -o ashift=9 \
  -O atime=off -O compression=lz4 -O xattr=sa \
  -m /store store raidz1 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737107 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF69D120817483313 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF6A4120817405910 \
  /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737102

# Set cache file for auto-import on boot
sudo zpool set cachefile=/etc/zfs/zpool.cache store

# Verify labels are on disk (not just in memory)
sudo zdb -l /dev/disk/by-id/ata-SSD_1TB_F94CF71C12081737107-part1 | grep -E 'name|guid'
```

---

## 6. Create Directory Structure

```bash
sudo mkdir -p /store/data/{admin,backups,books,movies,music,projects,school}
sudo mkdir -p /store/data/media/{certificates,general,mobile,pets,trips}
sudo mkdir -p /store/compose/navidrome/data
sudo mkdir -p /store/compose/photoprism/{db,storage}

sudo chown -R veganano:veganano /store/data /store/compose
sudo chown -R veganano:users /store/data/media
sudo chmod -R 775 /store/data/media /store/compose/photoprism
```

---

## 7. ZFS Auto-Import Service

Create `/etc/systemd/system/zfs-import-store.service`:
```ini
[Unit]
Description=Import ZFS store pool
DefaultDependencies=no
After=systemd-udev-settle.service
Before=zfs-mount.service local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -c 'zpool import -c /etc/zfs/zpool.cache -f store 2>/dev/null || for i in 1 2 3 4 5 6 7 8 9 10; do zpool import -f store 2>/dev/null && exit 0; sleep 5; done; exit 1'

[Install]
WantedBy=zfs-import.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable zfs-import-store.service
```

---

## 8. Start Sanoid Timer

```bash
sudo systemctl enable --now sanoid.timer
sudo systemctl status sanoid.timer
```

---

## 9. Navidrome (Docker via OMV Compose)

In OMV: **Services → Compose → Settings** — set shared folder to `compose [on store, compose/]`.

Create the compose file:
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

Start via OMV UI: **Services → Compose → Files → navidrome → Up**

Access at: `http://<pi-ip>:4533`

---

## 10. PhotoPrism (Podman via OMV Plugin)

In OMV: **Services → PhotoPrism**

Settings:
- **Port**: 2342
- **Images**: `photoprism-media [on store, data/media/]`
- **Application data**: `photoprism-data [on store, compose/photoprism/]`
- **Import**: None

Ensure directories exist with correct permissions (see Step 6), then click **Save**.

Check status:
```bash
sudo podman ps -a
sudo journalctl -u container-photoprism-app.service -n 20
```

Access at: `http://<pi-ip>:2342`

---

## Drive by-id Reference
| Device | by-id |
|--------|-------|
| sda | ata-SSD_1TB_F94CF71C12081737107 |
| sdb | ata-SSD_1TB_F94CF69D120817483313 |
| sdc | ata-SSD_1TB_F94CF6A4120817405910 |
| sdd | ata-SSD_1TB_F94CF71C12081737102 |
