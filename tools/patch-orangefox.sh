#!/system/bin/sh
# Install or update the automatic root-restore hook in both OrangeFox slots.
# Called by the rdes WebUI while Android is running with root.

set -e
W=/data/local/tmp/rdes-patch
B=/sdcard/Download/rdes/recovery-backup
mkdir -p "$W" "$B" /sdcard/Download/rdes

say() { printf '%s\n' "$*"; }
die() { say "ERROR: $*"; exit 1; }

find_magiskboot() {
  for f in /data/adb/ap/bin/magiskboot /data/adb/magisk/magiskboot \
           /data/adb/ksu/bin/magiskboot /data/adb/modules/*/tools/magiskboot; do
    [ -f "$f" ] && { printf '%s' "$f"; return; }
  done
  find /data/app -name libmagiskboot.so 2>/dev/null | head -1
}

SRC=$(find_magiskboot)
[ -n "$SRC" ] || die "magiskboot not found. Install KernelFlashermanager or place magiskboot in /data/adb/ap/bin/."
cp "$SRC" "$W/magiskboot" || die "cannot copy magiskboot"
chmod 0755 "$W/magiskboot"
M="$W/magiskboot"
$M 2>&1 | head -1 | grep -q MagiskBoot || die "magiskboot is not executable"

patch_slot() {
  S=$1
  P=/dev/block/by-name/recovery_$S
  D=$W/slot_$S
  BK=$B/recovery_$S.img
  [ -e "$P" ] || return 0

  # Keep the first known-good recovery image. Never replace it with a patched
  # image when this button is used again after a later ROM update.
  if [ ! -f "$BK" ]; then
    dd if="$P" of="$BK" bs=4M 2>/dev/null || die "cannot back up recovery_$S"
    [ "$(dd if="$BK" bs=8 count=1 2>/dev/null)" = ANDROID! ] || die "invalid backup for recovery_$S"
  fi

  mkdir -p "$D"
  dd if="$P" of="$D/current.img" bs=4M 2>/dev/null || die "cannot read recovery_$S"
  [ "$(dd if="$D/current.img" bs=8 count=1 2>/dev/null)" = ANDROID! ] || die "recovery_$S is not an Android boot image"
  cd "$D"
  rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header patched.img
  "$M" unpack -h current.img >/dev/null || die "cannot unpack recovery_$S"
  [ -f ramdisk.cpio ] || die "ramdisk missing in recovery_$S"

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

  "$M" repack current.img patched.img >/dev/null || die "cannot repack recovery_$S"
  [ -f patched.img ] || die "patched image missing for recovery_$S"
  rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header verify-runatboot.sh verify-postrecoveryboot.sh
  "$M" unpack -h patched.img >/dev/null || die "patched recovery_$S did not unpack"
  [ -f ramdisk.cpio ] || die "patched ramdisk missing in recovery_$S"
  "$M" cpio ramdisk.cpio "extract system/bin/runatboot.sh verify-runatboot.sh" >/dev/null 2>&1
  grep -q 'rdes-restore.sh pre' verify-runatboot.sh || die "early hook missing in recovery_$S"
  "$M" cpio ramdisk.cpio "extract system/bin/postrecoveryboot.sh verify-postrecoveryboot.sh" >/dev/null 2>&1
  grep -q 'rdes-restore.sh post' verify-postrecoveryboot.sh || die "post hook missing in recovery_$S"

  dd if=patched.img of="$P" bs=4M 2>/dev/null || die "flash recovery_$S failed"
  sync
  say "Flashed recovery_$S"
}

PATCHED=0
for S in a b; do
  P=/dev/block/by-name/recovery_$S
  [ -e "$P" ] || continue
  patch_slot "$S"
  PATCHED=$((PATCHED + 1))
done
[ "$PATCHED" -gt 0 ] || die "recovery partitions not found"
say "OK: OrangeFox restore hook updated in $PATCHED recovery slot(s)."
