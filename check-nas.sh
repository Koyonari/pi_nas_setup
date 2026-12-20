# THIS SHIT IS TO CHECK THAT EVERYTHING IS THERE AND STUFF WHEN CHANGING ETC


#!/usr/bin/env bash
# NAS setup check (read-only, changes nothing).
# Compares this Pi against the original docs (setup_from_scratch.md,
# nas_troubleshooting.md, backup_and_restore.md), adjusted for the
# 2x 4TB WD Red ZFS mirror instead of 4x SSD RAIDZ1.
#
# Run with:  sudo bash check-nas.sh

POOL=store
OWNER=veganano
DRIVES=(
  /dev/disk/by-id/ata-WDC_WD40EFRX-68WT0N0_WD-WCC4E4NTRZVC
  /dev/disk/by-id/ata-WDC_WD40EFRX-68WT0N0_WD-WCC4E7CX48FN
)
PASS=0; FAIL=0; WARN=0

ok()      { printf '  [ OK ]  %s\n' "$1"; PASS=$((PASS+1)); }
bad()     { printf '  [FAIL]  %s\n' "$1"; FAIL=$((FAIL+1)); }
warn()    { printf '  [WARN]  %s\n' "$1"; WARN=$((WARN+1)); }
info()    { printf '  [info]  %s\n' "$1"; }
section() { printf '\n== %s ==\n' "$1"; }
have()    { command -v "$1" >/dev/null 2>&1; }
http_code() { curl -s -o /dev/null -m 5 -w '%{http_code}' "$1" 2>/dev/null; }

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo:  sudo bash $0"
  exit 1
fi

# ---------------------------------------------------------------- boot config
section "Boot config and SATA controller"
CFG=/boot/firmware/config.txt
if grep -Eq '^[[:space:]]*dtparam=pciex1[[:space:]]*$' "$CFG"; then
  ok "dtparam=pciex1 is enabled"
else
  bad "dtparam=pciex1 missing or commented out in $CFG"
fi
if grep -Eq '^[[:space:]]*dtparam=pciex1_gen=3' "$CFG"; then
  info "PCIe Gen 3 is forced (optional; your old setup used it)"
else
  info "PCIe Gen 3 not forced, running Gen 2 (fine for 2 HDDs)"
fi
if have lspci && lspci | grep -qi 'JMB58'; then
  ok "JMicron JMB58x SATA controller detected"
  addr=$(lspci | awk '/JMB58/{print $1; exit}')
  link=$(lspci -vv -s "$addr" 2>/dev/null | grep -m1 'LnkSta:' | sed 's/^[[:space:]]*//')
  [ -n "$link" ] && info "$link"
else
  bad "JMicron SATA controller not found in lspci"
fi
if have vcgencmd; then
  thr=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
  if [ "$thr" = "0x0" ]; then ok "No power throttling (get_throttled = 0x0)"; else warn "get_throttled = $thr (power/thermal issue)"; fi
fi

# --------------------------------------------------------------------- drives
section "Drives"
for d in "${DRIVES[@]}"; do
  name=${d##*/}
  if [ ! -e "$d" ]; then
    bad "Drive not found: $name"
    continue
  fi
  if smartctl -H "$d" 2>/dev/null | grep -q PASSED; then
    ok "SMART health PASSED: $name"
  else
    bad "SMART health not PASSED: $name"
  fi
  bad_sectors=$(smartctl -A "$d" 2>/dev/null | awk '$1==5||$1==197||$1==198{s+=$10} END{print s+0}')
  if [ "$bad_sectors" = "0" ]; then
    ok "No reallocated/pending/uncorrectable sectors: $name"
  else
    warn "Bad-sector counters total $bad_sectors on $name"
  fi
  last=$(smartctl -l selftest "$d" 2>/dev/null | grep -m1 -E '^# ?1')
  case "$last" in
    *Extended*"Completed without error"*) ok "Last self-test is a clean extended test: $name" ;;
    *"Completed without error"*)           info "Last self-test passed (short): $name" ;;
    *)                                     warn "No clean self-test result found for $name" ;;
  esac
done
if grep -q '^md' /proc/mdstat 2>/dev/null; then
  warn "Old mdadm arrays still present in /proc/mdstat"
else
  ok "No leftover mdadm arrays"
fi
if grep -Eqs 'md12[67]' /etc/fstab /etc/mdadm/mdadm.conf; then
  warn "fstab or mdadm.conf still mention md126/md127"
else
  ok "No leftover md126/md127 entries in fstab or mdadm.conf"
fi

# ------------------------------------------------------------------ ZFS pool
section "ZFS pool '$POOL'"
if zpool list -H "$POOL" >/dev/null 2>&1; then
  ok "Pool is imported"
  health=$(zpool list -H -o health "$POOL")
  if [ "$health" = "ONLINE" ]; then ok "Pool health: ONLINE"; else bad "Pool health: $health"; fi
  if zpool status -x "$POOL" 2>/dev/null | grep -q 'is healthy'; then
    ok "No read/write/checksum errors reported"
  else
    bad "zpool status -x reports a problem"
  fi
  if zpool status "$POOL" | grep -q 'mirror-0'; then
    n=$(zpool status "$POOL" | grep -c 'ata-WDC')
    ok "Layout is a mirror ($n WD disks listed)"
  elif zpool status "$POOL" | grep -q 'raidz'; then
    info "Layout is RAIDZ (your old docs used RAIDZ1)"
  else
    warn "Layout is neither mirror nor RAIDZ (no redundancy?)"
  fi
  chk_prop() {
    val=$(zfs get -H -o value "$1" "$POOL" 2>/dev/null)
    if [ "$val" = "$2" ]; then ok "$1 = $val"; else bad "$1 = '$val' (expected $2)"; fi
  }
  chk_prop mountpoint /store
  chk_prop compression lz4
  chk_prop atime off
  chk_prop xattr sa
  chk_prop readonly off
  ash=$(zpool get -H -o value ashift "$POOL" 2>/dev/null)
  if [ "$ash" = "12" ]; then ok "ashift = 12 (right for 4K HDDs; old SSD pool used 9)"; else warn "ashift = $ash (expected 12)"; fi
  cf=$(zpool get -H -o value cachefile "$POOL" 2>/dev/null)
  # '-' means the default cache file (/etc/zfs/zpool.cache), which is fine
  # as long as that file exists and lists the pool.
  if [ "$cf" = "none" ]; then
    warn "cachefile is 'none' (run: zpool set cachefile=/etc/zfs/zpool.cache $POOL)"
  elif [ -s /etc/zfs/zpool.cache ] && grep -aq "$POOL" /etc/zfs/zpool.cache; then
    ok "pool is recorded in /etc/zfs/zpool.cache (cachefile: $cf)"
  else
    warn "/etc/zfs/zpool.cache is missing or doesn't list '$POOL' (run: zpool set cachefile=/etc/zfs/zpool.cache $POOL)"
  fi
  if [ "$(findmnt -n -o FSTYPE /store 2>/dev/null)" = "zfs" ]; then
    ok "/store is mounted from ZFS"
  else
    bad "/store is not a ZFS mount (writes would land on the SD card)"
  fi
  info "$(zpool status "$POOL" | grep -m1 'scan:' | sed 's/^[[:space:]]*//')"
else
  bad "Pool '$POOL' is not imported"
fi

section "ZFS services (boot import)"
for s in zfs-import-cache zfs-mount zfs-zed zfs.target; do
  st=$(systemctl is-enabled "$s" 2>/dev/null)
  if [ "$st" = "enabled" ] || [ "$st" = "static" ]; then ok "$s: $st"; else warn "$s: ${st:-not found}"; fi
done
if [ -f /etc/systemd/system/zfs-import-store.service ]; then
  info "Old custom zfs-import-store.service exists (not needed unless boot import fails)"
fi

# --------------------------------------------------------------------- sanoid
section "Sanoid snapshots"
if have sanoid; then
  ok "sanoid installed"
else
  bad "sanoid not installed"
fi
SC=/etc/sanoid/sanoid.conf
if [ -f "$SC" ]; then
  grep -Eq '^\[store\]' "$SC" && ok "sanoid.conf has [store]" || bad "sanoid.conf has no [store] section"
  for kv in "hourly = 21" "daily = 3" "monthly = 6"; do
    k=${kv%% *}; v=${kv##* }
    grep -Eq "^$k[[:space:]]*=[[:space:]]*$v([[:space:]]|\$)" "$SC" && ok "retention $kv" || warn "retention '$kv' not found in sanoid.conf"
  done
else
  bad "$SC not found"
fi
if [ "$(systemctl is-enabled sanoid.timer 2>/dev/null)" = "enabled" ] && systemctl is-active --quiet sanoid.timer; then
  ok "sanoid.timer enabled and active"
else
  bad "sanoid.timer not enabled/active"
fi
snaps=$(zfs list -H -t snapshot -o name -r "$POOL" 2>/dev/null | wc -l)
if [ "$snaps" -gt 0 ]; then ok "$snaps snapshot(s) exist"; else warn "No snapshots yet (wait for the next timer run)"; fi

# ---------------------------------------------------------------- directories
section "Directory structure and ownership"
dirs=(
  /store/data/admin /store/data/backups /store/data/books /store/data/movies
  /store/data/music /store/data/projects /store/data/school
  /store/data/media/certificates /store/data/media/general /store/data/media/mobile
  /store/data/media/pets /store/data/media/trips
  /store/compose/navidrome/data
  /store/compose/photoprism/db /store/compose/photoprism/storage
)
missing=0
for d in "${dirs[@]}"; do
  [ -d "$d" ] || { bad "Missing directory: $d"; missing=1; }
done
[ "$missing" = 0 ] && ok "All ${#dirs[@]} expected directories exist"
for d in /store/data /store/compose; do
  o=$(stat -c '%U' "$d" 2>/dev/null)
  [ "$o" = "$OWNER" ] && ok "$d owned by $OWNER" || warn "$d owned by '$o' (expected $OWNER)"
done
for d in /store/data/media /store/compose/photoprism; do
  g=$(stat -c '%G' "$d" 2>/dev/null); m=$(stat -c '%a' "$d" 2>/dev/null)
  if [ "$g" = "users" ] && [ "$m" = "775" ]; then ok "$d is group users, mode 775"; else warn "$d is group '$g', mode $m (expected users, 775)"; fi
done
[ -d /root/store-old ] && info "/root/store-old still exists (delete it when you are sure you do not need it)"

# ------------------------------------------------------------------- navidrome
section "Navidrome (Docker via OMV Compose)"
[ -f /store/compose/navidrome/navidrome.yml ] && ok "navidrome.yml exists" || bad "navidrome.yml missing"
[ -f /store/compose/navidrome/navidrome.env ] && ok "navidrome.env exists" || bad "navidrome.env missing"
if have docker; then
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -qi navidrome; then
    ok "Navidrome container running"
  else
    bad "Navidrome container not running"
  fi
else
  bad "docker not installed"
fi
code=$(http_code http://localhost:4533)
case "$code" in 200|301|302|307) ok "Navidrome answers on :4533 (HTTP $code)";; *) bad "Navidrome not answering on :4533 (got '$code')";; esac

# ------------------------------------------------------------------ photoprism
section "PhotoPrism (Podman via OMV plugin)"
if have podman; then
  names=$(podman ps --format '{{.Names}}' 2>/dev/null)
  echo "$names" | grep -qi 'photoprism.*app\|app.*photoprism' && ok "PhotoPrism app container running" || bad "PhotoPrism app container not running"
  echo "$names" | grep -qi 'photoprism.*db\|db.*photoprism'   && ok "PhotoPrism database container running" || bad "PhotoPrism database container not running"
else
  bad "podman not installed"
fi
code=$(http_code http://localhost:2342)
case "$code" in 200|301|302|307) ok "PhotoPrism answers on :2342 (HTTP $code)";; *) bad "PhotoPrism not answering on :2342 (got '$code')";; esac
for u in container-photoprism-db.service container-photoprism-app.service; do
  st=$(systemctl is-enabled "$u" 2>/dev/null)
  [ "$st" = "enabled" ] || info "$u is '$st' (confirm it comes back after a reboot)"
done

# ------------------------------------------------------------------------ OMV
section "OpenMediaVault shared folders"
OC=/etc/openmediavault/config.xml
if [ ! -f "$OC" ]; then
  bad "OMV config not found at $OC (is OpenMediaVault installed?)"
else
  for n in compose data photoprism-data photoprism-media; do
    grep -q "<name>$n</name>" "$OC" && ok "Shared folder '$n' defined" || warn "Shared folder '$n' not found in OMV config"
  done
  if grep -q '<name>backups</name>' "$OC"; then
    warn "Shared folder 'backups' still exists (clear the Compose backup folder, then delete it)"
  else
    ok "Old 'backups' shared folder is gone"
  fi
fi

# -------------------------------------------------------------------- backups
section "External backup (syncoid)"
if have syncoid; then ok "syncoid installed"; else warn "syncoid not found (comes with the sanoid package)"; fi
if zpool list -H -o name 2>/dev/null | grep -qx backup; then
  ok "A pool named 'backup' is imported"
else
  info "TODO: no external 'backup' pool yet. Create one and run: syncoid $POOL backup/$POOL"
fi

# --------------------------------------------------------------------- summary
section "Intentional differences from your old docs"
info "Mirror of 2x 4TB HDDs instead of RAIDZ1 of 4x 1TB SSDs"
info "ashift=12 (HDD) instead of 9 (SSD)"
info "No blkdiscard step (it was a workaround for the fake SSDs)"
info "Old drive by-id table is replaced by the two WD Red Plus IDs"

printf '\nSummary: %d OK, %d warnings, %d failures\n' "$PASS" "$WARN" "$FAIL"
[ "$FAIL" -eq 0 ]
