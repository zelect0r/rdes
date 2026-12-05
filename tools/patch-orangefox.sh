#!/system/bin/sh
# Install or update the automatic root-restore hook in both OrangeFox slots.
# Called by the rdes WebUI while Android is running with root.

set -e
W=/data/local/tmp/rdes-patch
B=/sdcard/Download/rdes/recovery-backup
mkdir -p "$W" "$B" /sdcard/Download/rdes
trap 'rm -rf "$W"' EXIT INT TERM

say() { printf '%s\n' "$*"; }
die() { say "ERROR: $*"; exit 1; }

progress() {
  [ -n "${RDES_HOOK_STATUS:-}" ] || return 0
  _PCT=$1
  _DETAIL=$2
  _PID=${RDES_HOOK_PID:-$$}
  _TMP=$RDES_HOOK_STATUS.tmp.$$
  printf 'STATE=running PCT=%s DETAIL=%s PID=%s\n' "$_PCT" "$_DETAIL" "$_PID" \
    > "$_TMP" 2>/dev/null || return 0
  mv -f "$_TMP" "$RDES_HOOK_STATUS" 2>/dev/null || :
}

progress_slot() {
  _LOCAL=$1
  _DETAIL=$2
  _PCT=$(( ((IDX - 1) * 100 + _LOCAL) / TOTAL ))
  progress "$_PCT" "slot_${S}_${_DETAIL}"
}

find_magiskboot() {
  for f in /data/adb/ap/bin/magiskboot /data/adb/magisk/magiskboot \
           /data/adb/ksu/bin/magiskboot /data/adb/modules/*/tools/magiskboot; do
    [ -f "$f" ] && { printf '%s' "$f"; return; }
  done
  find /data/app -maxdepth 5 -name libmagiskboot.so 2>/dev/null | head -1
}

progress 1 locating_magiskboot
SRC=$(find_magiskboot)
[ -n "$SRC" ] || die "magiskboot not found. Install KernelFlashermanager or place magiskboot in /data/adb/ap/bin/."
cp "$SRC" "$W/magiskboot" || die "cannot copy magiskboot"
chmod 0755 "$W/magiskboot"
M="$W/magiskboot"
progress 2 magiskboot_ready
$M 2>&1 | head -1 | grep -q MagiskBoot || die "magiskboot is not executable"

patch_slot() {
  S=$1
  IDX=$2
  TOTAL=$3
  P=/dev/block/by-name/recovery_$S
  D=$W/slot_$S
  BK=$B/recovery_$S.img
  [ -e "$P" ] || return 0
  progress_slot 5 backup

  # Keep the first known-good recovery image. Never replace it with a patched
  # image when this button is used again after a later ROM update.
  if [ ! -f "$BK" ]; then
    dd if="$P" of="$BK" bs=4M 2>/dev/null || die "cannot back up recovery_$S"
    [ "$(dd if="$BK" bs=8 count=1 2>/dev/null)" = ANDROID! ] || die "invalid backup for recovery_$S"
  fi
  progress_slot 15 backed_up

  rm -rf "$D"
  mkdir -p "$D"
  dd if="$P" of="$D/current.img" bs=4M 2>/dev/null || die "cannot read recovery_$S"
  [ "$(dd if="$D/current.img" bs=8 count=1 2>/dev/null)" = ANDROID! ] || die "recovery_$S is not an Android boot image"
  progress_slot 25 read_image
  cd "$D"
  rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header patched.img
  "$M" unpack -h current.img >/dev/null || die "cannot unpack recovery_$S"
  [ -f ramdisk.cpio ] || die "ramdisk missing in recovery_$S"
  progress_slot 35 unpacked

  "$M" cpio ramdisk.cpio "extract system/bin/runatboot.sh runatboot.sh" >/dev/null 2>&1 \
    || die "runatboot.sh missing in recovery_$S"
  if ! grep -q 'rdes-restore.sh pre' runatboot.sh; then
    awk '
      $0 == "exit 0" && !done {
        print "# rdes: automatic restore before FBE decryption"
        print "if [ -x /data/unencrypted/rdes-restore.sh ]; then"
        print "  /data/unencrypted/rdes-restore.sh pre"
        print "fi"
        done = 1
      }
      { print }
      END { if (!done) exit 1 }
    ' runatboot.sh > runatboot-new.sh || die "cannot patch runatboot.sh in recovery_$S"
    "$M" cpio ramdisk.cpio "add 0755 system/bin/runatboot.sh runatboot-new.sh" >/dev/null \
      || die "cannot add runatboot.sh to recovery_$S"
  fi
  progress_slot 48 early_hook

  if ! "$M" cpio ramdisk.cpio "extract system/bin/postrecoveryboot.sh postrecoveryboot.sh" >/dev/null 2>&1; then
    cat > postrecoveryboot.sh <<'EOF'
#!/sbin/sh
exit 0
EOF
  fi
  if ! grep -q 'rdes-restore.sh post' postrecoveryboot.sh; then
    awk '
      $0 == "exit 0" && !done {
        print "# rdes: automatic restore after FBE decryption"
        print "if [ -x /data/unencrypted/rdes-restore.sh ]; then"
        print "  /data/unencrypted/rdes-restore.sh post"
        print "fi"
        done = 1
      }
      { print }
      END {
        if (!done) {
          print "# rdes: automatic restore after FBE decryption"
          print "if [ -x /data/unencrypted/rdes-restore.sh ]; then"
          print "  /data/unencrypted/rdes-restore.sh post"
          print "fi"
        }
      }
    ' postrecoveryboot.sh > postrecoveryboot-new.sh || die "cannot patch postrecoveryboot.sh in recovery_$S"
    "$M" cpio ramdisk.cpio "add 0755 system/bin/postrecoveryboot.sh postrecoveryboot-new.sh" >/dev/null \
      || die "cannot add postrecoveryboot.sh to recovery_$S"
  fi
  progress_slot 62 recovery_hook

  "$M" repack current.img patched.img >/dev/null || die "cannot repack recovery_$S"
  [ -f patched.img ] || die "patched image missing for recovery_$S"
  progress_slot 76 repacked
  rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header verify-runatboot.sh verify-postrecoveryboot.sh
  "$M" unpack -h patched.img >/dev/null || die "patched recovery_$S did not unpack"
  [ -f ramdisk.cpio ] || die "patched ramdisk missing in recovery_$S"
  "$M" cpio ramdisk.cpio "extract system/bin/runatboot.sh verify-runatboot.sh" >/dev/null 2>&1
  grep -q 'rdes-restore.sh pre' verify-runatboot.sh || die "early hook missing in recovery_$S"
  "$M" cpio ramdisk.cpio "extract system/bin/postrecoveryboot.sh verify-postrecoveryboot.sh" >/dev/null 2>&1
  grep -q 'rdes-restore.sh post' verify-postrecoveryboot.sh || die "post hook missing in recovery_$S"
  progress_slot 88 verified

  dd if=patched.img of="$P" bs=4M 2>/dev/null || die "flash recovery_$S failed"
  sync
  progress_slot 92 flashed
  say "Flashed recovery_$S"
}

PATCHED=0
TOTAL=0
for S in a b; do
  P=/dev/block/by-name/recovery_$S
  [ -e "$P" ] && TOTAL=$((TOTAL + 1))
done
[ "$TOTAL" -gt 0 ] || die "recovery partitions not found"
INDEX=0
for S in a b; do
  P=/dev/block/by-name/recovery_$S
  [ -e "$P" ] || continue
  INDEX=$((INDEX + 1))
  patch_slot "$S" "$INDEX" "$TOTAL"
  PATCHED=$((PATCHED + 1))
done
[ "$PATCHED" -gt 0 ] || die "recovery partitions not found"
# One timeline entry in the same format as webui.sh timeline_log.
_TL=/data/adb/rdes/timeline.log
_LT=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
printf '%s|hook update ok slots=%s\n' "$_LT" "$PATCHED" >> "$_TL" 2>/dev/null
_LN=$(wc -l < "$_TL" 2>/dev/null)
case "$_LN" in ''|*[!0-9]*) _LN=0 ;; esac
[ "$_LN" -gt 400 ] && tail -n 200 "$_TL" > "$_TL.tmp" 2>/dev/null && mv -f "$_TL.tmp" "$_TL" 2>/dev/null
say "OK: OrangeFox restore hook updated in $PATCHED recovery slot(s)."
