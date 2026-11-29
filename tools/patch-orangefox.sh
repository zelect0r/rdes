#!/system/bin/sh
# rdes: add the automatic root-restore hook to both OrangeFox recovery slots.
# Run as root in Android:  su -c 'sh tools/patch-orangefox.sh'
# Reapply after every OrangeFox update. Original images are backed up first.

set -e
W=/data/local/tmp/rdes-patch
B=/sdcard/Download/rdes/recovery-backup
mkdir -p "$W" "$B" /sdcard/Download/rdes

say() { printf '%s\n' "$*"; }
die() { say "ERROR: $*"; exit 1; }

# magiskboot may be installed as a normal binary or hidden in an app's lib dir.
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

# Back up both recovery slots before touching anything.
for S in a b; do
  P=/dev/block/by-name/recovery_$S
  [ -e "$P" ] && dd if="$P" of="$B/recovery_$S.img" bs=4M 2>/dev/null
done
IMG=$B/recovery_b.img
[ -f "$IMG" ] || IMG=$B/recovery_a.img
[ -f "$IMG" ] || die "recovery partition not found"
printf 'ANDROID!' > "$W/magic.check"
[ "$(dd if="$IMG" bs=8 count=1 2>/dev/null)" = "ANDROID!" ] || die "not an Android boot image: $IMG"
say "Backup: $B/recovery_a.img, $B/recovery_b.img"

cd "$W"
rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header new-boot.img
$M unpack -h "$IMG" >/dev/null || die "unpack failed"
[ -f ramdisk.cpio ] || die "ramdisk.cpio missing"

# Insert the early hook before the final exit of runatboot.sh.
$M cpio ramdisk.cpio "extract system/bin/runatboot.sh runatboot.sh" >/dev/null || die "runatboot.sh missing"
awk '
  $0 == "exit 0" && !done {
    print "# rdes: automatic restore before FBE decryption"
    print "if [ -x /data/unencrypted/rdes-restore.sh ]; then"
    print "  /data/unencrypted/rdes-restore.sh pre"
    print "fi"
    done = 1
  }
  { print }
' runatboot.sh > runatboot-new.sh
grep -q 'rdes-restore.sh pre' runatboot-new.sh || die "failed to patch runatboot.sh"
$M cpio ramdisk.cpio "add 0755 system/bin/runatboot.sh runatboot-new.sh" >/dev/null

# Fallback hook after decryption (path is reachable again by then).
cat > postrecoveryboot.sh <<'EOF'
#!/sbin/sh
# rdes: automatic restore fallback after FBE decryption.
if [ -x /data/unencrypted/rdes-restore.sh ]; then
  /data/unencrypted/rdes-restore.sh post
fi
exit 0
EOF
$M cpio ramdisk.cpio "add 0755 system/bin/postrecoveryboot.sh postrecoveryboot.sh" >/dev/null

$M repack "$IMG" recovery-patched.img >/dev/null || die "repack failed"
[ -f recovery-patched.img ] || die "patched image not created"

# Verify the patched image before flashing it.
mkdir -p verify
cd verify
rm -f kernel kernel_dtb ramdisk.cpio second dtb extra recovery_dtbo header
$M unpack "$W/recovery-patched.img" >/dev/null || die "patched image does not unpack"
$M cpio ramdisk.cpio "exists system/bin/postrecoveryboot.sh" >/dev/null || die "hook missing in patched image"
$M cpio ramdisk.cpio "extract system/bin/runatboot.sh runatboot-check.sh" >/dev/null
grep -q 'rdes-restore.sh pre' runatboot-check.sh || die "early hook missing in patched image"
cd "$W"

for S in a b; do
  P=/dev/block/by-name/recovery_$S
  [ -e "$P" ] || continue
  dd if=recovery-patched.img of="$P" bs=4M 2>/dev/null || die "flash recovery_$S failed"
  say "Flashed recovery_$S"
done
sync
say "OK: OrangeFox hook installed. Reapply after every OrangeFox update."
