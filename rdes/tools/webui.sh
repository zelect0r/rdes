#!/system/bin/sh
#
# Root Disable Enable Switch WebUI helper — läuft als root über die Manager-Bridge.
# Aktionen: status | prepare | disable | enable | doctor | restore
# Ausgabe: KEY=value Zeilen (status) oder OK/Fehlermeldung.

ROOT=/data/adb/rdes
DIR=/sdcard/Download/rdes
MDIR=/data/media/0/Download/rdes
ASSETS=/data/adb/modules/rdes/assets
MARK=$ROOT/disable-root
ACT="$1"

# Patched-image names we accept, in priority order. `boot.img` stays reserved
# for the stock/root-off image, so a Magisk-patched boot.img does not need a
# rename: magisk_patched*.img is picked up directly.
ON_PATTERNS='apatch*.img magisk_patched*.img magisk*.img kernelsu*.img ksu*.img rooted*.img boot-patched*.img boot_patched*.img patched*.img'

say() { printf '%s\n' "$*"; }

slot() {
  SLOT=$(getprop ro.boot.slot_suffix 2>/dev/null)
  if [ -z "$SLOT" ]; then
    SLOT=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null \
      | grep '^androidboot.slot_suffix=' | head -1 | cut -d= -f2)
  fi
  printf '%s' "$SLOT"
}

bootdev() {
  S=$(slot)
  [ -n "$S" ] || return 1
  printf '/dev/block/by-name/boot%s' "$S"
}

off_image() {
  [ -f "$DIR/boot.img" ] && { printf '%s' "$DIR/boot.img"; return; }
  [ -f "$MDIR/boot.img" ] && { printf '%s' "$MDIR/boot.img"; return; }
  [ -f "$ROOT/images/boot-off.img" ] && printf '%s' "$ROOT/images/boot-off.img"
}

on_image() {
  for base in "$DIR" "$MDIR"; do
    for pat in $ON_PATTERNS; do
      for f in "$base"/$pat; do
        [ -f "$f" ] && { printf '%s' "$f"; return; }
      done
    done
  done
  [ -f "$ROOT/images/boot-on.img" ] && printf '%s' "$ROOT/images/boot-on.img"
}

have_on_image() {
  for base in "$DIR" "$MDIR"; do
    for pat in $ON_PATTERNS; do
      for f in "$base"/$pat; do [ -f "$f" ] && return 0; done
    done
  done
  return 1
}

magic_ok() {
  [ -f "$1" ] || return 1
  dd if="$1" bs=8 count=1 2>/dev/null | grep -q 'ANDROID!'
}

boot_is_patched() {
  B=$(bootdev) || return 1
  [ -e "$B" ] || return 1
  grep -a -m1 -q 'KernelPatch' "$B" 2>/dev/null
}

# FBE devices skip the ORS before the PIN prompt. The real restore therefore
# lives in /data/unencrypted and is called by a small hook in OrangeFox's
# ramdisk (runatboot.sh before decryption, postrecoveryboot.sh after it).
# The boot block is baked in from Android because recovery has no slot prop.
write_ors() {
  _ON=$1
  _B=$2
  _ORS=/cache/recovery/openrecoveryscript
  _U=/data/unencrypted
  mkdir -p "$_U" 2>/dev/null
  cp "$_ON" "$_U/rdes-on.img" 2>/dev/null || cp "$_ON" /data/cache/rdes-on.img 2>/dev/null || :
  cat > "$_U/rdes-restore.sh" <<EOF
#!/sbin/sh
# rdes: OrangeFox startup hook. Restores root before the FBE prompt.
M=$_U/rdes-pending
[ -f "\$M" ] || exit 0
F=$_U/rdes-on.img
[ -f "\$F" ] || F=/data/cache/rdes-on.img
[ -f "\$F" ] || for pat in apatch*.img magisk_patched*.img magisk*.img kernelsu*.img ksu*.img rooted*.img boot-patched*.img boot_patched*.img patched*.img; do for f in /data/media/0/Download/rdes/\$pat; do [ -f "\$f" ] && F=\$f && break 2; done; done
B=$_B
[ -e "\$B" ] || B=/dev/block/by-name/boot
if [ -f "\$F" ] && dd if="\$F" of="\$B" bs=4M 2>/dev/null; then
  sync
  echo "rdes: restored \$F -> \$B" > $_U/rdes-restore.log
else
  echo "rdes: FAILED (\$F -> \$B)" > $_U/rdes-restore.log
fi
rm -f "\$M" "$_ORS" /cache/recovery/rdes-restore.sh /data/cache/rdes-on.img 2>/dev/null
sleep 1
/system/bin/reboot system
EOF
  chmod 0755 "$_U/rdes-restore.sh" 2>/dev/null || return 1
  : > "$_U/rdes-pending" 2>/dev/null || return 1
  # ORS fallback for unencrypted devices; the line stays well below 512 bytes.
  printf 'cmd sh %s/rdes-restore.sh\nreboot\n' "$_U" > "$_ORS" 2>/dev/null || return 1
  chmod 0644 "$_ORS" 2>/dev/null
}

case "$ACT" in
  status)
    S=$(slot)
    B=$(bootdev)
    OFF=$(off_image)
    ON=$(on_image)
    if [ -n "$B" ] && [ -e "$B" ] && boot_is_patched; then BSD=on; else BSD=off; fi
    magic_ok "$OFF" && OOK=yes || OOK=no
    magic_ok "$ON" && NOK=yes || NOK=no
    if [ -f "$DIR/root-on.zip" ] || [ -f "$MDIR/root-on.zip" ]; then ZIP=yes; else ZIP=no; fi
    [ -f /cache/recovery/openrecoveryscript ] && ORS=yes || ORS=no
    [ -f "$ROOT/images/boot-on.img" ] && DON=yes || DON=no
    [ -f "$ROOT/images/boot-off.img" ] && DOFF=yes || DOFF=no
    ENC=$(getprop ro.crypto.state 2>/dev/null)
    [ "$ENC" = encrypted ] && ENC=yes || ENC=no
    [ -f /data/unencrypted/rdes-pending ] && PEND=yes || PEND=no
    [ -x /data/unencrypted/rdes-restore.sh ] && HOOK=yes || HOOK=no
    # APatch/Magisk WebUI exec() returns only the LAST line (libsu fastCmd),
    # therefore the whole status must fit into a single line.
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} BOOT_STATE=$BSD OFF_IMG=${OFF:-missing} OFF_OK=$OOK ON_IMG=${ON:-missing} ON_OK=$NOK ZIP=$ZIP ORS=$ORS ENCRYPTED=$ENC PENDING=$PEND HOOK=$HOOK DEFAULT_ON=$DON DEFAULT_OFF=$DOFF"
    ;;

  prepare)
    mkdir -p "$DIR" "$MDIR" "$ROOT/images" 2>/dev/null
    # Keep a first-copy backup of both recovery slots in the rdes folder.
    # Existing backups are never overwritten (they may contain the stock
    # recovery from before the OrangeFox hook was installed).
    for S in a b; do
      P=/dev/block/by-name/recovery_$S
      [ -e "$P" ] || continue
      for BASE in "$DIR" "$MDIR"; do
        T=$BASE/recovery_$S.img
        [ -f "$T" ] && continue
        TMP=$T.tmp
        rm -f "$TMP" 2>/dev/null
        if dd if="$P" of="$TMP" bs=4M 2>/dev/null && magic_ok "$TMP"; then
          mv "$TMP" "$T" 2>/dev/null || rm -f "$TMP"
        else
          rm -f "$TMP" 2>/dev/null
        fi
      done
    done
    if [ -f "$ASSETS/root-on.zip" ]; then
      [ -f "$DIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$DIR/root-on.zip" 2>/dev/null
      [ -f "$MDIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$MDIR/root-on.zip" 2>/dev/null
    fi
    # Fruehere Defaults aus /data/adb/root-toggle uebernehmen, falls vorhanden
    if [ ! -f "$ROOT/images/boot-on.img" ] && [ -f /data/adb/root-toggle/images/boot-on.img ]; then
      cp /data/adb/root-toggle/images/boot-on.img "$ROOT/images/boot-on.img" 2>/dev/null
    fi
    if [ ! -f "$ROOT/images/boot-off.img" ] && [ -f /data/adb/root-toggle/images/boot-off.img ]; then
      cp /data/adb/root-toggle/images/boot-off.img "$ROOT/images/boot-off.img" 2>/dev/null
    fi
    if [ ! -f "$ROOT/images/boot-on.img" ]; then
      B=$(bootdev) || exit 1
      [ -e "$B" ] || exit 1
      dd if="$B" of="$ROOT/images/boot-on.img" bs=4M 2>/dev/null || exit 1
    fi
    if [ ! -f "$ROOT/images/boot-off.img" ] && [ -f /data/adb/ap/ori.img ]; then
      cp /data/adb/ap/ori.img "$ROOT/images/boot-off.img" 2>/dev/null
    fi
    say "OK"
    ;;

  disable)
    if [ ! -f "$MARK" ]; then
      : > "$MARK" 2>/dev/null
      say "CONFIRM"
      exit 0
    fi
    OFF=$(off_image)
    if ! magic_ok "$OFF"; then
      rm -f "$MARK"
      say "ERROR: kein gueltiges boot.img (ANDROID! fehlt)."
      exit 1
    fi
    B=$(bootdev) || { rm -f "$MARK"; say "ERROR: Boot-Slot unbekannt."; exit 1; }
    [ -e "$B" ] || { rm -f "$MARK"; say "ERROR: $B fehlt."; exit 1; }
    ON=$(on_image)
    if ! have_on_image && [ -f "$ROOT/images/boot-on.img" ]; then
      cp "$ROOT/images/boot-on.img" "$MDIR/apatch.img" 2>/dev/null
      [ -f "$MDIR/apatch.img" ] || cp "$ROOT/images/boot-on.img" "$DIR/apatch.img" 2>/dev/null
    fi
    if [ -f "$ASSETS/root-on.zip" ]; then
      [ -f "$DIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$DIR/root-on.zip" 2>/dev/null
      [ -f "$MDIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$MDIR/root-on.zip" 2>/dev/null
    fi
    # OrangeFox ORS: kurze "cmd"-Zeile, Logik liegt in rdes-restore.sh.
    if ! write_ors "$ON" "$B"; then
      rm -f "$MARK"
      say "ERROR: ORS nicht schreibbar."
      exit 1
    fi
    if ! dd if="$OFF" of="$B" bs=4M 2>/dev/null; then
      rm -f "$MARK"
      say "ERROR: dd fehlgeschlagen."
      exit 1
    fi
    sync
    rm -f "$MARK"
    say "OK: Stock-Image geflasht. Nach Reboot ist Root aus. OrangeFox booten -> gepatchtes Image wird per Startup-Hook automatisch zurueckgespielt."
    ;;

  enable)
    ON=$(on_image)
    if ! magic_ok "$ON"; then
      say "ERROR: kein gueltiges gepatchtes Image (ANDROID! fehlt)."
      exit 1
    fi
    B=$(bootdev) || { say "ERROR: Boot-Slot unbekannt."; exit 1; }
    [ -e "$B" ] || { say "ERROR: $B fehlt."; exit 1; }
    if ! dd if="$ON" of="$B" bs=4M 2>/dev/null; then
      say "ERROR: dd fehlgeschlagen."
      exit 1
    fi
    sync
    rm -f /cache/recovery/openrecoveryscript /cache/recovery/rdes-restore.sh \
          /cache/recovery/rdes-restore.log /data/cache/rdes-on.img \
          /data/unencrypted/rdes-pending /data/unencrypted/rdes-on.img \
          /data/unencrypted/rdes-restore.log 2>/dev/null
    say "OK: Root-Image geflasht, ausstehender Disable entfernt. Nach Reboot ist Root an."
    ;;

  restore)
    mkdir -p "$DIR" "$MDIR"
    if [ -f "$ROOT/images/boot-off.img" ]; then
      [ -e "$DIR/boot.img" ] || cp "$ROOT/images/boot-off.img" "$DIR/boot.img" 2>/dev/null
      [ -e "$MDIR/boot.img" ] || cp "$ROOT/images/boot-off.img" "$MDIR/boot.img" 2>/dev/null
    fi
    if [ -f "$ROOT/images/boot-on.img" ]; then
      if ! have_on_image; then
        cp "$ROOT/images/boot-on.img" "$MDIR/apatch.img" 2>/dev/null
        [ -f "$MDIR/apatch.img" ] || cp "$ROOT/images/boot-on.img" "$DIR/apatch.img" 2>/dev/null
      fi
    fi
    if [ -f "$ASSETS/root-on.zip" ]; then
      [ -e "$DIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$DIR/root-on.zip" 2>/dev/null
      [ -e "$MDIR/root-on.zip" ] || cp "$ASSETS/root-on.zip" "$MDIR/root-on.zip" 2>/dev/null
    fi
    say "OK: Defaults in den Ordner kopiert (vorhandene Dateien blieben unberuehrt)."
    ;;

  doctor)
    # Read-only pre-flight check. Nothing is written or flashed here.
    S=$(slot)
    B=$(bootdev)
    OFF=$(off_image)
    ON=$(on_image)
    ST=/data/unencrypted/rdes-on.img
    [ -f "$ST" ] || ST=/data/cache/rdes-on.img
    [ -n "$S" ] && SOK=yes || SOK=no
    [ -n "$B" ] && [ -e "$B" ] && DOK=yes || DOK=no
    magic_ok "$B" && BM=yes || BM=no
    boot_is_patched && BP=yes || BP=no
    magic_ok "$OFF" && OM=yes || OM=no
    magic_ok "$ON" && NM=yes || NM=no
    magic_ok "$ST" && SM=yes || SM=no
    [ -f /data/unencrypted/rdes-pending ] && PEND=yes || PEND=no
    HOOK=no
    if [ -x /data/unencrypted/rdes-restore.sh ] \
      && grep -q 'rdes-pending' /data/unencrypted/rdes-restore.sh 2>/dev/null; then
      HOOK=yes
    fi
    OW=no
    if [ -d /cache/recovery ] && [ -w /cache/recovery ]; then OW=yes; fi
    ENC=$(getprop ro.crypto.state 2>/dev/null)
    [ "$ENC" = encrypted ] && ENC=yes || ENC=no
    HT=no
    command -v sha256sum >/dev/null 2>&1 && HT=yes
    BH=none; OH=none; NH=none; SH=none; RH=none
    if [ "$HT" = yes ]; then
      [ "$DOK" = yes ] && BH=$(sha256sum "$B" 2>/dev/null | cut -d' ' -f1)
      [ "$OM" = yes ] && OH=$(sha256sum "$OFF" 2>/dev/null | cut -d' ' -f1)
      [ "$NM" = yes ] && NH=$(sha256sum "$ON" 2>/dev/null | cut -d' ' -f1)
      [ -f "$ST" ] && SH=$(sha256sum "$ST" 2>/dev/null | cut -d' ' -f1)
      if [ "$BP" = yes ]; then RH=$NH; else RH=$OH; fi
    fi
    RM=skip; BMAT=skip; BSM=skip
    EXPECT=patched
    [ "$BP" = yes ] || EXPECT=stock
    if [ "$HT" = yes ]; then
      if [ "$SH" != none ] && [ "$NH" != none ]; then
        [ "$SH" = "$NH" ] && RM=yes || RM=no
      fi
      if [ "$BH" != none ] && [ "$RH" != none ]; then
        [ "$BH" = "$RH" ] && BMAT=yes || BMAT=no
      fi
      if [ "$BH" != none ] && [ "$SH" != none ]; then
        [ "$BH" = "$SH" ] && BSM=yes || BSM=no
      fi
    fi
    # One KEY=value line: WebUI bridges return only the last output line.
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} SLOT_OK=$SOK DEV_OK=$DOK BOOT_STATE=$BP BOOT_MAGIC=$BM OFF_MAGIC=$OM ON_MAGIC=$NM STAGED=${ST} STAGED_MAGIC=$SM PENDING=$PEND HOOK=$HOOK ORS_WRITABLE=$OW ENCRYPTED=$ENC HASH_TOOL=$HT BOOT_SHA=$BH ON_SHA=$NH OFF_SHA=$OH STAGED_SHA=$SH EXPECTED=$EXPECT RESTORE_MATCH=$RM BOOT_MATCH=$BMAT BOOT_VS_STAGED=$BSM"
    ;;

  *)
    say "usage: webui.sh status|prepare|disable|enable|doctor|restore"
    exit 1
    ;;
esac
