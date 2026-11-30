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

# crDroid keybox handoff. The key name and the value format are detected from
# the running ROM instead of being hardcoded: crDroid 13 and 17 do not use the
# same representation. Nothing is written unless a keybox-looking value is
# already present in Settings.Secure.
KBDIR=$ROOT/keybox
KBTRICKY=/data/adb/tricky_store/keybox.xml
KBFILE=$KBDIR/keybox.xml
KBSRC=$KBDIR/source
KBKEYFILE=$KBDIR/secure-key
KBFMTFILE=$KBDIR/secure-format
KBSEC=$KBDIR/secure-backup
KBUNSET=$KBDIR/secure-unset
KBTARGET=$KBDIR/target-backup
KBTARGETUNSET=$KBDIR/target-unset
KBPATCH=$KBDIR/patch-backup
KBPATCHUNSET=$KBDIR/patch-unset
KBTARGETSRC=/data/adb/tricky_store/target.txt
KBPIF=$KBDIR/pif-backup
KBPIFUNSET=$KBDIR/pif-unset
KBPIFIMPORTED=$KBDIR/pif-imported
KBPIFPATH=$KBDIR/pif-source
PIFKEY=spoof_pif_config
KBSTATE=$KBDIR/crdroid-applied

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

# Newest timestamped dump wins, so an OTA/APatch update can be adopted without
# overwriting the existing image. Dumps are only created while root is on.
newest_dump() {
  _N=
  for _BASE in "$DIR" "$MDIR"; do
    for _F in "$_BASE"/apatch-on-*.img; do
      [ -f "$_F" ] || continue
      if [ -z "$_N" ] || [ "$_F" -nt "$_N" ]; then _N=$_F; fi
    done
  done
  [ -n "$_N" ] && printf '%s' "$_N"
}

on_image() {
  _D=$(newest_dump)
  [ -n "$_D" ] && { printf '%s' "$_D"; return; }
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
  [ -n "$(newest_dump)" ] && return 0
  for base in "$DIR" "$MDIR"; do
    for pat in $ON_PATTERNS; do
      for f in "$base"/$pat; do [ -f "$f" ] && return 0; done
    done
  done
  return 1
}

magic_ok() {
  # Block devices (boot_<slot>) are not regular files - accept any existing node.
  [ -e "$1" ] || return 1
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

# First-copy backup of both recovery slots. Best effort: a missing or invalid
# partition must never block the root toggle. Called by Prepare folder and
# automatically before Disable Root.
backup_recoveries() {
  for _S in a b; do
    _P=/dev/block/by-name/recovery_$_S
    [ -e "$_P" ] || continue
    for _BASE in "$DIR" "$MDIR"; do
      _T=$_BASE/recovery_$_S.img
      [ -f "$_T" ] && continue
      mkdir -p "$_BASE" 2>/dev/null || continue
      _TMP=$_T.tmp
      rm -f "$_TMP" 2>/dev/null
      if dd if="$_P" of="$_TMP" bs=4M 2>/dev/null && magic_ok "$_TMP"; then
        mv "$_TMP" "$_T" 2>/dev/null || rm -f "$_TMP"
      else
        rm -f "$_TMP" 2>/dev/null
      fi
    done
  done
}

# ---- crDroid keybox handoff ------------------------------------------------
kb_source() {
  for _F in /data/adb/tricky_store/keybox.xml /data/adb/teesim/keybox.xml \
            "$MDIR/keybox.xml" "$DIR/keybox.xml"; do
    [ -s "$_F" ] || continue
    printf '%s' "$_F"
    return 0
  done
  return 1
}

kb_patch_source() {
  for _F in /data/adb/tricky_store/security_patch.txt \
            /data/adb/tricky_store/patch.txt; do
    [ -s "$_F" ] || continue
    printf '%s' "$_F"
    return 0
  done
  return 1
}

# crDroid needs a PIF config in Settings.Secure in addition to the keybox,
# targets and patch level. Without it a root-off handoff drops to BASIC even
# when TrickyStore's keybox is valid. Prefer the installed Integrity Box /
# PlayIntegrityFix configuration, then a user-supplied copy in the rdes folder.
kb_pif_source() {
  for _F in /data/adb/modules/playintegrityfix/custom.pif.json \
            /data/adb/modules/playintegrityfix/custom.pif.prop \
            /data/adb/modules/playintegrityfix/pif.json \
            /data/adb/modules/playintegrityfix/pif.prop \
            /data/adb/Box-Brain/PIF/custom-pif \
            "$MDIR/pif.json" "$DIR/pif.json" \
            "$MDIR/pif.prop" "$DIR/pif.prop"; do
    [ -s "$_F" ] || continue
    printf '%s' "$_F"
    return 0
  done
  return 1
}

kb_read_xml() {
  _X=$(cat "$1" 2>/dev/null) || return 1
  _BOM=$(printf '\357\273\277')
  case "$_X" in "$_BOM"*) _X=${_X#"$_BOM"};; esac
  # Strip leading whitespace one character at a time; PEM blocks inside the
  # XML keep their newlines.
  while :; do
    case "$_X" in [[:space:]]*) _X=${_X#?};; *) break;; esac
  done
  while :; do
    case "$_X" in *[[:space:]]) _X=${_X%?};; *) break;; esac
  done
  case "$_X" in \<*) ;; *) return 1;; esac
  printf '%s' "$_X" | grep -Eq '<Keybox|<AndroidAttestation' || return 1
  printf '%s' "$_X"
}

kb_value_is_xml() {
  case "$1" in \<*) return 0;; esac
  printf '%s' "$1" | base64 -d 2>/dev/null | head -c 8192 \
    | grep -Eq '<Keybox|<AndroidAttestation'
}

# Find the Secure key crDroid actually uses and whether it stores raw XML or
# base64. Prefer keybox/tricky keys over generic spoof keys. Values are read
# with "settings get" because raw XML contains newlines and would be split if
# the "settings list" output were parsed line by line.
kb_detect() {
  _BEST=$(settings list secure 2>/dev/null | sed -n 's/=.*//p' | sort -u \
    | while read -r _K; do
      [ -n "$_K" ] || continue
      case "$_K" in *[!A-Za-z0-9_.-]*) continue ;; esac
      case "$_K" in
        *keybox*|*Keybox*|*tricky*|*Tricky*) _SCORE=2 ;;
        *spoof*|*Spoof*) _SCORE=1 ;;
        *) continue ;;
      esac
      _V=$(settings get secure "$_K" 2>/dev/null) || continue
      kb_value_is_xml "$_V" || continue
      case "$_V" in \<*) _F=raw ;; *) _F=base64 ;; esac
      printf '%s|%s|%s\n' "$_SCORE" "$_K" "$_F"
    done | sort -rn | head -1)
  [ -n "$_BEST" ] || return 1
  printf '%s' "$_BEST" | cut -d'|' -f2,3
}

# Back up the current crDroid PIF config before the import overwrites it.
# Missing source is not fatal here: kb_apply_pif() reports it separately.
kb_backup_pif() {
  [ -f "$KBPIFPATH" ] && return 0
  mkdir -p "$KBDIR" 2>/dev/null || return 1
  _SRC=$(kb_pif_source 2>/dev/null) || return 0
  printf '%s\n' "$_SRC" > "$KBPIFPATH" 2>/dev/null || return 1
  _CUR=$(settings get secure "$PIFKEY" 2>/dev/null)
  if [ "$_CUR" = null ] || [ -z "$_CUR" ]; then
    : > "$KBPIFUNSET" 2>/dev/null || return 1
    : > "$KBPIF" 2>/dev/null || return 1
  else
    rm -f "$KBPIFUNSET" 2>/dev/null || :
    printf '%s' "$_CUR" > "$KBPIF" 2>/dev/null || return 1
  fi
  chmod 0600 "$KBPIF" 2>/dev/null || :
  return 0
}

# Older handoffs predate PIF support. Treat their live PIF value as part of the
# handoff so Undo removes it instead of leaving a root-off spoof behind.
kb_pif_migrate() {
  [ -f "$KBSTATE" ] || return 0
  if [ ! -f "$KBPIFPATH" ] && [ ! -f "$KBPIF" ] && [ ! -f "$KBPIFUNSET" ] \
     && [ ! -f "$KBPIFIMPORTED" ]; then
    : > "$KBPIFIMPORTED" 2>/dev/null || :
  fi
}

kb_backup() {
  kb_backup_pif || return 1
  # First handoff wins: a later import must never overwrite the original.
  [ -f "$KBSRC" ] && return 0
  mkdir -p "$KBDIR" 2>/dev/null || return 1
  chmod 0700 "$KBDIR" 2>/dev/null || :
  cp "$1" "$KBFILE" 2>/dev/null || return 1
  printf '%s\n' "$1" > "$KBSRC" 2>/dev/null || return 1
  printf '%s\n' "$KBKEY" > "$KBKEYFILE" 2>/dev/null || return 1
  printf '%s\n' "$KBFMT" > "$KBFMTFILE" 2>/dev/null || return 1
  _CUR=$(settings get secure "$KBKEY" 2>/dev/null)
  if [ "$_CUR" = null ] || [ -z "$_CUR" ]; then
    : > "$KBUNSET" 2>/dev/null || return 1
    : > "$KBSEC" 2>/dev/null || return 1
  else
    rm -f "$KBUNSET" 2>/dev/null || :
    printf '%s' "$_CUR" > "$KBSEC" 2>/dev/null || return 1
  fi
  # crDroid seeds spoof_trickystore_target when a keybox is first loaded.
  # Save it too so Undo leaves no side effects behind.
  _T=$(settings get secure spoof_trickystore_target 2>/dev/null)
  if [ "$_T" = null ] || [ -z "$_T" ]; then
    : > "$KBTARGETUNSET" 2>/dev/null || return 1
    : > "$KBTARGET" 2>/dev/null || return 1
  else
    rm -f "$KBTARGETUNSET" 2>/dev/null || :
    printf '%s' "$_T" > "$KBTARGET" 2>/dev/null || return 1
  fi
  # crDroid also needs TrickyStore's patch level for STRONG. Save any existing
  # value before overwriting it with /data/adb/tricky_store/security_patch.txt.
  _P=$(settings get secure spoof_trickystore_patch 2>/dev/null)
  if [ "$_P" = null ] || [ -z "$_P" ]; then
    : > "$KBPATCHUNSET" 2>/dev/null || return 1
    : > "$KBPATCH" 2>/dev/null || return 1
  else
    rm -f "$KBPATCHUNSET" 2>/dev/null || :
    printf '%s' "$_P" > "$KBPATCH" 2>/dev/null || return 1
  fi
  chmod 0600 "$KBFILE" "$KBSEC" "$KBTARGET" "$KBPATCH" 2>/dev/null || :
}

# Copy TrickyStore's target list and patch level into crDroid's Secure keys.
# crDroid defaults to AUTO targets and no patch spoof, which drops to BASIC
# when TrickyStore is no longer active. The `!` target syntax is understood by
# both implementations.
kb_apply_ts_config() {
  _FAIL=0
  if [ -s "$KBTARGETSRC" ]; then
    _T=$(tr -d '\r' < "$KBTARGETSRC" 2>/dev/null)
    if [ -z "$_T" ]; then
      _FAIL=1
    else
      settings put secure spoof_trickystore_target "$_T" 2>/dev/null || _FAIL=1
    fi
  fi
  _PSRC=$(kb_patch_source 2>/dev/null)
  if [ -n "$_PSRC" ]; then
    _P=$(tr -d '\r' < "$_PSRC" 2>/dev/null)
    if [ -z "$_P" ]; then
      _FAIL=1
    else
      settings put secure spoof_trickystore_patch "$_P" 2>/dev/null || _FAIL=1
    fi
  fi
  return "$_FAIL"
}

# Copy the installed PlayIntegrityFix / Integrity Box config into crDroid's
# spoof_pif_config. crDroid without a PIF config returns BASIC even with a
# valid keybox, target list and patch level.
kb_apply_pif() {
  kb_backup_pif || return 1
  _SRC=$(kb_pif_source 2>/dev/null) || return 1
  _V=$(tr -d '\r' < "$_SRC" 2>/dev/null) || return 1
  [ -n "$_V" ] || return 1
  settings put secure "$PIFKEY" "$_V" 2>/dev/null || return 1
  : > "$KBPIFIMPORTED" 2>/dev/null || return 1
  printf '%s\n' "$_SRC" > "$KBPIFPATH" 2>/dev/null || :
  return 0
}

# Restore the Secure values that existed before the import. Used by both the
# manual keybox-restore action and the root-on handback.
kb_config_back() {
  kb_pif_migrate
  _FAIL=0
  if [ -f "$KBTARGETUNSET" ]; then
    settings delete secure spoof_trickystore_target 2>/dev/null || _FAIL=1
  elif [ -f "$KBTARGET" ]; then
    _T=$(cat "$KBTARGET" 2>/dev/null)
    settings put secure spoof_trickystore_target "$_T" 2>/dev/null || _FAIL=1
  fi
  if [ -f "$KBPATCHUNSET" ]; then
    settings delete secure spoof_trickystore_patch 2>/dev/null || _FAIL=1
  elif [ -f "$KBPATCH" ]; then
    _P=$(cat "$KBPATCH" 2>/dev/null)
    settings put secure spoof_trickystore_patch "$_P" 2>/dev/null || _FAIL=1
  fi
  if [ -f "$KBPIFUNSET" ]; then
    settings delete secure "$PIFKEY" 2>/dev/null || _FAIL=1
  elif [ -f "$KBPIF" ]; then
    _V=$(cat "$KBPIF" 2>/dev/null)
    settings put secure "$PIFKEY" "$_V" 2>/dev/null || _FAIL=1
  elif [ -f "$KBPIFIMPORTED" ]; then
    settings delete secure "$PIFKEY" 2>/dev/null || _FAIL=1
  fi
  return "$_FAIL"
}

kb_import() {
  _SRC=$(kb_source) || { say "ERROR: keine keybox.xml gefunden."; return 1; }
  _XML=$(kb_read_xml "$_SRC") || { say "ERROR: keybox.xml ist kein XML."; return 1; }
  # A previous attempt may have backed up the original but failed before the
  # marker was written; reuse its key/format instead of detecting a new one.
  if [ -f "$KBSTATE" ] || [ -f "$KBKEYFILE" ]; then
    KBKEY=$(cat "$KBKEYFILE" 2>/dev/null)
    KBFMT=$(cat "$KBFMTFILE" 2>/dev/null)
  else
    # crDroid 13 / branch 17.0 always uses this key and unwrapped base64.
    # Mirror an existing keybox value if one is found; otherwise use the
    # documented default so the button works without a manual pre-import.
    _DET=$(kb_detect 2>/dev/null) || _DET='spoof_trickystore_keybox|base64'
    KBKEY=$(printf '%s' "$_DET" | cut -d'|' -f1)
    KBFMT=$(printf '%s' "$_DET" | cut -d'|' -f2)
  fi
  [ -n "$KBKEY" ] || { say "ERROR: crDroid-Keybox-Key unbekannt."; return 1; }
  [ -n "$KBFMT" ] || KBFMT=base64
  kb_backup "$_SRC" || { say "ERROR: Backup der Keybox fehlgeschlagen."; return 1; }
  if [ "$KBFMT" = raw ]; then
    _VAL=$_XML
  else
    _VAL=$(printf '%s' "$_XML" | base64 2>/dev/null | tr -d '\n')
  fi
  [ -n "$_VAL" ] || { say "ERROR: Keybox konnte nicht kodiert werden."; return 1; }
  settings put secure "$KBKEY" "$_VAL" 2>/dev/null || {
    say "ERROR: Settings.Secure nicht schreibbar."
    return 1
  }
  printf '%s\n' "$(date +%s 2>/dev/null)" > "$KBSTATE" 2>/dev/null || :
  if ! kb_apply_ts_config; then
    say "ERROR: Keybox importiert, aber Target/Patch nicht übernommen."
    return 1
  fi
  _PIFMSG=' PIF: nicht gefunden.'
  if kb_apply_pif; then _PIFMSG=' PIF: importiert.'; fi
  say "OK: Keybox nach crDroid importiert ($KBKEY, $KBFMT).$_PIFMSG"
}

kb_restore() {
  [ -f "$KBSTATE" ] || return 0
  KBKEY=$(cat "$KBKEYFILE" 2>/dev/null)
  [ -n "$KBKEY" ] || { say "ERROR: Keybox-Restore unvollständig."; return 1; }
  _FAIL=0
  if [ -f "$KBUNSET" ]; then
    settings delete secure "$KBKEY" 2>/dev/null || _FAIL=1
  else
    _OLD=$(cat "$KBSEC" 2>/dev/null)
    settings put secure "$KBKEY" "$_OLD" 2>/dev/null || _FAIL=1
  fi
  kb_config_back || _FAIL=1
  _SRC=$(cat "$KBSRC" 2>/dev/null)
  if [ -n "$_SRC" ] && [ -f "$KBFILE" ]; then
    cp "$KBFILE" "$_SRC" 2>/dev/null || _FAIL=1
    chmod 0644 "$_SRC" 2>/dev/null || :
    chown root:root "$_SRC" 2>/dev/null || :
  else
    _FAIL=1
  fi
  if [ "$_FAIL" -ne 0 ]; then
    say "ERROR: Keybox-Restore unvollständig (Original blieb gesichert)."
    return 1
  fi
  rm -f "$KBSTATE" "$KBFILE" "$KBSRC" "$KBKEYFILE" "$KBFMTFILE" \
        "$KBSEC" "$KBUNSET" "$KBTARGET" "$KBTARGETUNSET" \
        "$KBPATCH" "$KBPATCHUNSET" "$KBPIF" "$KBPIFUNSET" \
        "$KBPIFIMPORTED" "$KBPIFPATH" 2>/dev/null
  say "OK: Original-Keybox wiederhergestellt ($KBKEY)."
}

# Undo path: give the XML back to TrickyStore and remove crDroid's base64
# keybox while the patched boot image is being written. Unlike kb_restore()
# this does NOT put an old Secure value back — root-on means TrickyStore owns
# the keybox again.
kb_handback() {
  [ -f "$KBSTATE" ] || return 0
  _FAIL=0
  KBKEY=$(cat "$KBKEYFILE" 2>/dev/null)
  [ -n "$KBKEY" ] || KBKEY=spoof_trickystore_keybox
  settings delete secure "$KBKEY" 2>/dev/null || _FAIL=1
  kb_config_back || _FAIL=1
  _SRC=$(cat "$KBSRC" 2>/dev/null)
  if [ -n "$_SRC" ] && [ -f "$KBFILE" ]; then
    cp "$KBFILE" "$_SRC" 2>/dev/null || _FAIL=1
    chmod 0644 "$_SRC" 2>/dev/null || :
    chown root:root "$_SRC" 2>/dev/null || :
    if [ "$_SRC" != "$KBTRICKY" ]; then
      mkdir -p "$(dirname "$KBTRICKY")" 2>/dev/null || :
      cp "$KBFILE" "$KBTRICKY" 2>/dev/null || _FAIL=1
      chmod 0644 "$KBTRICKY" 2>/dev/null || :
      chown root:root "$KBTRICKY" 2>/dev/null || :
    fi
  else
    _FAIL=1
  fi
  if [ "$_FAIL" -ne 0 ]; then
    say "ERROR: Keybox-Rueckgabe unvollstaendig (Backup blieb erhalten)."
    return 1
  fi
  rm -f "$KBSTATE" "$KBFILE" "$KBSRC" "$KBKEYFILE" "$KBFMTFILE" \
        "$KBSEC" "$KBUNSET" "$KBTARGET" "$KBTARGETUNSET" \
        "$KBPATCH" "$KBPATCHUNSET" "$KBPIF" "$KBPIFUNSET" \
        "$KBPIFIMPORTED" "$KBPIFPATH" 2>/dev/null
  say "OK: Keybox an TrickyStore zurueckgegeben; crDroid-Keybox entfernt ($KBKEY)."
}

# Clear cached Play Integrity verdicts so the next check reflects the current
# boot state. Used by the manual button and automatically by disable/enable.
play_reset() {
  _FAIL=0
  for _P in com.google.android.gms com.google.android.gms.persistent \
             com.google.android.vending com.google.android.gsf; do
    am force-stop "$_P" >/dev/null 2>&1 || :
  done
  pm clear com.google.android.gms 2>/dev/null || _FAIL=1
  pm clear com.android.vending 2>/dev/null || _FAIL=1
  pm clear com.google.android.gsf 2>/dev/null || :
  if [ "$_FAIL" -ne 0 ]; then
    say "ERROR: Play-Daten konnten nicht geloescht werden."
    return 1
  fi
  say "OK: Play Store und Play Services zurueckgesetzt."
  return 0
}

crdroid_detected() {
  for _P in ro.crdroid.version ro.crdroid.build.version org.crdroid.version ro.crdroid.device; do
    _V=$(getprop "$_P" 2>/dev/null)
    [ -n "$_V" ] && [ "$_V" != null ] && return 0
  done
  return 1
}

keybox_valid() {
  _F=$1
  [ -n "$_F" ] && [ -s "$_F" ] || return 1
  grep -q -e '<AndroidAttestation' -e '<AndroidKeybox' "$_F" 2>/dev/null || return 1
  grep -q -e '</AndroidAttestation>' -e '</AndroidKeybox>' "$_F" 2>/dev/null || return 1
  return 0
}

target_valid() {
  _F=/data/adb/tricky_store/target.txt
  [ -s "$_F" ] || return 1
  grep -q -e 'com.google.android.gms' -e 'com.android.vending' "$_F" 2>/dev/null
}

pif_valid() {
  _F=$1
  [ -n "$_F" ] && [ -s "$_F" ] || return 1
  grep -q 'FINGERPRINT=' "$_F" 2>/dev/null
}

dump_on_image() {
  boot_is_patched || return 1
  B=$(bootdev) || return 1
  [ -e "$B" ] || return 1
  mkdir -p "$DIR" 2>/dev/null || return 1
  TS=$(date +%Y%m%d-%H%M%S 2>/dev/null)
  [ -n "$TS" ] || TS=manual
  OUT="$DIR/apatch-on-$TS.img"
  [ -e "$OUT" ] && return 1
  TMP="$OUT.tmp"
  rm -f "$TMP" 2>/dev/null
  dd if="$B" of="$TMP" bs=4M 2>/dev/null || { rm -f "$TMP"; return 1; }
  if ! magic_ok "$TMP"; then rm -f "$TMP"; return 1; fi
  mv "$TMP" "$OUT" 2>/dev/null || { rm -f "$TMP"; return 1; }
  printf '%s' "$OUT"
}

export_report() {
  mkdir -p "$DIR" 2>/dev/null || return 1
  F="$DIR/rdes-report.txt"
  { printf 'rdes state report - %s\n' "$(date 2>/dev/null)"
    sh "$0" status
    sh "$0" doctor
  } > "$F" 2>/dev/null || return 1
  [ -s "$F" ] || return 1
  printf '%s' "$F"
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
    KBS=$(kb_source 2>/dev/null) && { KBS_PATH=$KBS; KBS=yes; } || KBS=no
    [ -f "$KBSTATE" ] && KBI=yes || KBI=no
    [ -f "$KBFILE" ] && KBB=yes || KBB=no
    [ -f "$KBKEYFILE" ] && KBK=$(cat "$KBKEYFILE" 2>/dev/null) || KBK=none
    [ -f "$KBFMTFILE" ] && KBF=$(cat "$KBFMTFILE" 2>/dev/null) || KBF=none
    KPV=$(settings get secure "$PIFKEY" 2>/dev/null)
    if [ "$KPV" = null ] || [ -z "$KPV" ]; then KBP=no; else KBP=yes; fi
    [ -f "$KBPIFPATH" ] && KBPATH=$(cat "$KBPIFPATH" 2>/dev/null) || KBPATH=none
    # APatch/Magisk WebUI exec() returns only the LAST line (libsu fastCmd),
    # therefore the whole status must fit into a single line.
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} BOOT_STATE=$BSD OFF_IMG=${OFF:-missing} OFF_OK=$OOK ON_IMG=${ON:-missing} ON_OK=$NOK ZIP=$ZIP ORS=$ORS ENCRYPTED=$ENC PENDING=$PEND HOOK=$HOOK DEFAULT_ON=$DON DEFAULT_OFF=$DOFF KB_SOURCE=$KBS KB_PATH=${KBS_PATH:-none} KB_IMPORTED=$KBI KB_BACKUP=$KBB KB_KEY=${KBK:-none} KB_FORMAT=${KBF:-none} KB_PIF=$KBP KB_PIF_PATH=${KBPATH:-none}"
    ;;

  prepare)
    mkdir -p "$DIR" "$MDIR" "$ROOT/images" 2>/dev/null
    # Keep a first-copy backup of both recovery slots in the rdes folder.
    # Existing backups are never overwritten (they may contain the stock
    # recovery from before the OrangeFox hook was installed).
    backup_recoveries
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
    backup_recoveries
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
    if play_reset >/dev/null 2>&1; then
      PLAYMSG=' Play-Daten zurueckgesetzt.'
    else
      PLAYMSG=' Hinweis: Play-Reset nicht moeglich.'
    fi
    say "OK: Stock-Image geflasht. Nach Reboot ist Root aus. OrangeFox booten -> gepatchtes Image wird per Startup-Hook automatisch zurueckgespielt.$PLAYMSG"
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
    KBFAIL=0
    if KBMSG=$(kb_handback 2>&1); then KBFAIL=0; else KBFAIL=1; fi
    if play_reset >/dev/null 2>&1; then
      PLAYMSG=' Play-Daten zurueckgesetzt.'
    else
      PLAYMSG=' Hinweis: Play-Reset nicht moeglich.'
    fi
    if [ "$KBFAIL" -ne 0 ]; then
      say "ERROR: Root-Image geflasht, aber Keybox-Rueckgabe unvollständig: ${KBMSG#ERROR: }$PLAYMSG"
    else
      say "OK: Root-Image geflasht, ausstehender Disable entfernt. Nach Reboot ist Root an. $KBMSG$PLAYMSG"
    fi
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
    # Read-only SELinux state (status only - no patch, no setenforce).
    SMODE=$(getenforce 2>/dev/null)
    [ -n "$SMODE" ] || SMODE=unknown
    SBOOT=$(getprop ro.boot.selinux 2>/dev/null)
    [ -n "$SBOOT" ] || SBOOT=none
    SARG=no
    grep -q 'androidboot.selinux=' /proc/cmdline 2>/dev/null && SARG=yes
    KBS=$(kb_source 2>/dev/null) || KBS=
    XOK=no
    keybox_valid "$KBS" && XOK=yes
    TOK=no
    target_valid && TOK=yes
    POK=no
    PPATH=$(cat "$KBPIFPATH" 2>/dev/null)
    [ -n "$PPATH" ] && pif_valid "$PPATH" && POK=yes
    CRD=no
    crdroid_detected && CRD=yes
    # One KEY=value line: WebUI bridges return only the last output line.
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} SLOT_OK=$SOK DEV_OK=$DOK BOOT_STATE=$BP BOOT_MAGIC=$BM OFF_MAGIC=$OM ON_MAGIC=$NM STAGED=${ST} STAGED_MAGIC=$SM PENDING=$PEND HOOK=$HOOK ORS_WRITABLE=$OW ENCRYPTED=$ENC HASH_TOOL=$HT BOOT_SHA=$BH ON_SHA=$NH OFF_SHA=$OH STAGED_SHA=$SH EXPECTED=$EXPECT RESTORE_MATCH=$RM BOOT_MATCH=$BMAT BOOT_VS_STAGED=$BSM SELINUX_MODE=$SMODE SELINUX_BOOT=$SBOOT SELINUX_ARG=$SARG KB_XML_OK=$XOK KB_TARGET_OK=$TOK KB_PIF_OK=$POK CRDROID=$CRD"
    ;;

  play-reset)
    play_reset || exit 1
    ;;

  crdroid)
    if crdroid_detected; then say "CRDROID=yes"; else say "CRDROID=no"; fi
    ;;

  dump-on)
    OUT=$(dump_on_image) || { say "ERROR: aktives Boot-Image konnte nicht gesichert werden."; exit 1; }
    say "OK_DUMP:$OUT"
    ;;

  export)
    F=$(export_report) || { say "ERROR: Bericht konnte nicht geschrieben werden."; exit 1; }
    say "OK_EXPORT:$F"
    ;;

  keybox-import)
    if KBMSG=$(kb_import 2>&1); then
      if crdroid_detected; then say "$KBMSG"; else say "$KBMSG WARN: CRDROID=no"; fi
    else
      say "$KBMSG"
      exit 1
    fi
    ;;

  keybox-restore)
    kb_restore || exit 1
    ;;

  *)
    say "usage: webui.sh status|prepare|disable|enable|doctor|restore|keybox-import|keybox-restore|play-reset|crdroid|dump-on|export"
    exit 1
    ;;
esac
