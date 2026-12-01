#!/system/bin/sh
#
# Root Disable Enable Switch WebUI helper - läuft als root über die Manager-Bridge.
# Aktionen: status | prepare | disable | enable | doctor | restore
# Ausgabe: KEY=value Zeilen (status) oder OK/Fehlermeldung.

ROOT=/data/adb/rdes
DIR=/sdcard/Download/rdes
MDIR=/data/media/0/Download/rdes
MODDIR=/data/adb/modules/rdes
ASSETS=$MODDIR/assets
HOOK_UPDATE_STATE=$ROOT/.hook-update-status
HOOK_UPDATE_LOG=$ROOT/.hook-update.log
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

hook_update_progress() {
  [ -n "${RDES_HOOK_STATUS:-}" ] || return 0
  _PCT=$1
  _DETAIL=$2
  _PID=${RDES_HOOK_PID:-$$}
  printf 'STATE=running PCT=%s DETAIL=%s PID=%s\n' "$_PCT" "$_DETAIL" "$_PID" \
    > "$RDES_HOOK_STATUS.tmp.$$" 2>/dev/null || return 0
  mv -f "$RDES_HOOK_STATUS.tmp.$$" "$RDES_HOOK_STATUS" 2>/dev/null || :
}

hook_update_busy() {
  [ -f "$HOOK_UPDATE_STATE" ] || return 1
  grep -q '^STATE=running' "$HOOK_UPDATE_STATE" 2>/dev/null || return 1
  _PID=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$HOOK_UPDATE_STATE" 2>/dev/null)
  [ -n "$_PID" ] && kill -0 "$_PID" 2>/dev/null
}

hook_update_status() {
  [ -f "$HOOK_UPDATE_STATE" ] || { printf 'STATE=idle DETAIL=idle\n'; return; }
  if hook_update_busy; then
    cat "$HOOK_UPDATE_STATE"
  elif grep -q '^STATE=running' "$HOOK_UPDATE_STATE" 2>/dev/null; then
    printf 'STATE=failed DETAIL=INTERRUPTED\n'
  else
    cat "$HOOK_UPDATE_STATE"
  fi
}

hook_update_worker() {
  _TASK=$1
  mkdir -p "$ROOT" 2>/dev/null || return 1
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$HOOK_UPDATE_STATE.tmp" || return 1
  mv -f "$HOOK_UPDATE_STATE.tmp" "$HOOK_UPDATE_STATE" || return 1
  RDES_HOOK_STATUS=$HOOK_UPDATE_STATE
  RDES_HOOK_PID=$$
  RDES_HOOK_TASK=$_TASK
  export RDES_HOOK_STATUS RDES_HOOK_PID RDES_HOOK_TASK
  if sh "$0" "$_TASK" > "$HOOK_UPDATE_LOG" 2>&1; then
    printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$HOOK_UPDATE_STATE.tmp"
  else
    _PCT=$(sed -n 's/.*PCT=\([0-9][0-9]*\).*/\1/p' "$HOOK_UPDATE_STATE" 2>/dev/null)
    printf 'STATE=failed PCT=%s DETAIL=HOOK_UPDATE_FAILED PID=%s\n' "${_PCT:-0}" "$$" > "$HOOK_UPDATE_STATE.tmp"
  fi
  mv -f "$HOOK_UPDATE_STATE.tmp" "$HOOK_UPDATE_STATE" 2>/dev/null
}

restore_script_update() {
  if [ "${RDES_HOOK_TASK:-}" = hook-update ]; then
    hook_update_progress 97 restore_script
  else
    hook_update_progress 10 validate_restore
  fi
  [ -f /data/unencrypted/rdes-pending ] || {
    say 'ERROR: Keine ausstehende Wiederherstellung.'
    return 1
  }
  _ST=/data/unencrypted/rdes-on.img
  [ -f "$_ST" ] || _ST=/data/cache/rdes-on.img
  magic_ok "$_ST" || {
    say 'ERROR: Ausstehendes Root-Image fehlt oder ist ungueltig.'
    return 1
  }
  _B=$(bootdev) || { say 'ERROR: Boot-Slot unbekannt.'; return 1; }
  if [ "${RDES_HOOK_TASK:-}" = hook-update ]; then
    hook_update_progress 99 write_restore_script
  else
    hook_update_progress 85 write_restore_script
  fi
  if ! write_ors "$_ST" "$_B" no; then
    say 'ERROR: Restore-Script konnte nicht aktualisiert werden.'
    return 1
  fi
}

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
# The Android slot is embedded as a fallback; recovery re-detects the active
# slot at restore time because ROM updates can switch A/B slots.
write_ors() {
  _ON=$1
  _B=$2
  _COPY_IMAGE=${3:-yes}
  _ORS=/cache/recovery/openrecoveryscript
  _U=/data/unencrypted
  mkdir -p "$_U" 2>/dev/null
  if [ "$_COPY_IMAGE" = yes ]; then
    cp "$_ON" "$_U/rdes-on.img" 2>/dev/null || cp "$_ON" /data/cache/rdes-on.img 2>/dev/null || return 1
  fi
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
S=\$(getprop ro.boot.slot_suffix 2>/dev/null)
case "\$S" in a|_a) S=_a ;; b|_b) S=_b ;; *) S= ;; esac
if [ -z "\$S" ]; then
  S=\$(tr ' ' '\n' < /proc/cmdline 2>/dev/null | sed -n 's/^androidboot.slot_suffix=//p' | head -1)
  case "\$S" in a|_a) S=_a ;; b|_b) S=_b ;; *) S= ;; esac
fi
if [ -n "\$S" ]; then
  B=/dev/block/by-name/boot\$S
  if [ ! -e "\$B" ]; then
    echo "rdes: FAILED (active slot=\$S, boot partition missing: \$B)" > $_U/rdes-restore.log
    exit 1
  fi
else
  # Older recovery builds may not expose the active slot; only then use the
  # Android-side slot captured when Disable Root staged this restore.
  [ -e "\$B" ] || B=/dev/block/by-name/boot
fi
if [ -f "\$F" ] && dd if="\$F" of="\$B" bs=4M 2>/dev/null; then
  sync
  echo "rdes: restored \$F -> \$B (slot=\${S:-fallback})" > $_U/rdes-restore.log
  rm -f "\$M" "$_ORS" /cache/recovery/rdes-restore.sh /data/cache/rdes-on.img 2>/dev/null
  sleep 1
  /system/bin/reboot system
else
  echo "rdes: FAILED (\$F -> \$B, slot=\${S:-fallback})" > $_U/rdes-restore.log
  # Keep the pending marker and image so the post-decryption hook or a
  # manual retry can try again. Never reboot as if the restore succeeded.
  exit 1
fi
EOF
  chmod 0755 "$_U/rdes-restore.sh" 2>/dev/null || return 1
  : > "$_U/rdes-pending" 2>/dev/null || return 1
  # ORS fallback for unencrypted devices, the line stays well below 512 bytes.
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
  # Strip leading whitespace one character at a time. PEM blocks inside the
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
  # marker was written, reuse its key/format instead of detecting a new one.
  if [ -f "$KBSTATE" ] || [ -f "$KBKEYFILE" ]; then
    KBKEY=$(cat "$KBKEYFILE" 2>/dev/null)
    KBFMT=$(cat "$KBFMTFILE" 2>/dev/null)
  else
    # crDroid 13 / branch 17.0 always uses this key and unwrapped base64.
    # Mirror an existing keybox value if one is found, otherwise use the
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
# this does NOT put an old Secure value back - root-on means TrickyStore owns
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

# --- OTA payload tools (read-only, never flashes or reboots) -----------------
PD="$(dirname "$0")/payload_dump"
PAYLOAD_CACHE="$DIR/payload-dump.bin"
PAYLOAD_MARK="$DIR/.payload-source"

payload_sources() {
  {
    find /sdcard/Download -type f \( -iname '*.zip' -o -iname 'payload.bin' \) 2>/dev/null
    [ -f "$PAYLOAD_CACHE" ] && printf '%s\n' "$PAYLOAD_CACHE"
  } | sort -u | while IFS= read -r f; do
    case "$f" in
      /sdcard/Download/rdes/*) printf '0%s\n' "$f" ;;
      *) printf '1%s\n' "$f" ;;
    esac
  done | sort | sed 's/^[01]//' | while IFS= read -r f; do
    printf '%s|' "$f"
  done
}

payload_resolve() {
  _S="$1"
  [ -n "$_S" ] && [ -e "$_S" ] || return 1
  case "$_S" in
    *.zip)
      [ -x "$PD" ] || return 1
      _SIZE=$(stat -c %s "$_S" 2>/dev/null)
      _MARK="$_S $_SIZE"
      if [ -s "$PAYLOAD_CACHE" ] && [ -f "$PAYLOAD_MARK" ] &&
         [ "$(cat "$PAYLOAD_MARK" 2>/dev/null)" = "$_MARK" ]; then
        printf '%s' "$PAYLOAD_CACHE"
        return 0
      fi
      mkdir -p "$DIR" 2>/dev/null || return 1
      rm -f "$PAYLOAD_CACHE.tmp" 2>/dev/null
      unzip -p "$_S" payload.bin > "$PAYLOAD_CACHE.tmp" 2>/dev/null || return 1
      [ -s "$PAYLOAD_CACHE.tmp" ] || { rm -f "$PAYLOAD_CACHE.tmp"; return 1; }
      mv -f "$PAYLOAD_CACHE.tmp" "$PAYLOAD_CACHE" 2>/dev/null || return 1
      printf '%s' "$_MARK" > "$PAYLOAD_MARK" 2>/dev/null
      printf '%s' "$PAYLOAD_CACHE"
      ;;
    *)
      printf '%s' "$_S"
      ;;
  esac
}

payload_fail() {
  printf 'ERROR=%s\n' "$1"
  exit 1
}

# --- crDroid OTA downloader (16 ranges, verified, never flashes/reboots) ----
OTA_CACHE="$ROOT/ota.json"
OTA_SOURCE="$ROOT/ota-source"
OTA_DEVICES="$ROOT/ota-devices.json"
OTA_BRANCHES="$ROOT/ota-branches.json"
OTA_BRANCH_TMP="$ROOT/.ota-branch.json"
OTA_SELECTED="$ROOT/ota-device"
OTA_BRANCH_SEL="$ROOT/ota-branch-sel"
OTA_STATE="$DIR/.ota-status"
OTA_FETCH_STATE="$DIR/.ota-fetch-status"
OTA_PARTS="$DIR/.ota-parts"

ota_fail() {
  printf 'ERROR=%s\n' "$1"
  exit 1
}

ota_fail_status() {
  ota_status failed 0 0 "${3:-0}" "${2:-none}" "$1"
}

ota_safe() {
  printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g'
}

verify_entry() {
  F=$(ota_safe "${1##*/}")
  H="$2"
  Z="$3"
  DEST="$4"
  [ -n "$F" ] && [ -n "$H" ] && [ -n "$Z" ] || ota_fail "OTA_BAD_ENTRY"
  P="$DEST/$F"
  [ -f "$P" ] || ota_fail "VERIFY_MISSING"
  S=$(stat -c %s "$P" 2>/dev/null)
  [ "$S" = "$Z" ] || ota_fail "SIZE_MISMATCH"
  G=$(sha256sum "$P" 2>/dev/null | cut -d' ' -f1)
  [ "$G" = "$H" ] || ota_fail "HASH_MISMATCH"
  say "OK_VERIFY NAME=$F SIZE=$S SHA256=$G FILE=$P"
}

ota_target() {
  T="$1"
  [ -n "$T" ] || T="$DIR"
  case "$T" in
    /sdcard/Download|/sdcard/Download/*) ;;
    *) return 1 ;;
  esac
  case "$T" in
    *..*|*'~'*|*';'*|*'|'*|*'&'*) return 1 ;;
  esac
  while [ "$T" != "${T%/}" ]; do T="${T%/}"; done
  printf '%s' "$T"
}

ota_device() {
  D=$(getprop ro.crdroid.device 2>/dev/null)
  [ -n "$D" ] || return 1
  printf '%s' "$(ota_safe "$(printf '%s' "$D" | tr 'A-Z' 'a-z')")"
}

los_device() {
  D=$(getprop ro.crdroid.device 2>/dev/null)
  [ -n "$D" ] || D=$(getprop ro.product.device 2>/dev/null)
  [ -n "$D" ] || return 1
  printf '%s' "$(ota_safe "$D")"
}

ota_channel() {
  V=$(getprop ro.crdroid.version 2>/dev/null)
  [ -n "$V" ] || V=$(getprop ro.build.version.release 2>/dev/null)
  [ -n "$V" ] || return 1
  case "$V" in *.*) ;; *) V="$V.0" ;; esac
  printf '%s' "$(ota_safe "$V")"
}

ota_branches_fetch() {
  URL="https://api.github.com/repos/crdroidandroid/android_vendor_crDroidOTA/branches?per_page=100"
  mkdir -p "$ROOT" || return 1
  rm -f "$OTA_BRANCHES.tmp" 2>/dev/null
  curl -fLsS -H 'Accept: application/vnd.github+json' --connect-timeout 15 \
    --max-time 90 -o "$OTA_BRANCHES.tmp" "$URL" || return 1
  [ -s "$OTA_BRANCHES.tmp" ] || return 1
  grep -q '"name"' "$OTA_BRANCHES.tmp" || return 1
  mv -f "$OTA_BRANCHES.tmp" "$OTA_BRANCHES" || return 1
}

ota_branches() {
  if [ ! -s "$OTA_BRANCHES" ] || [ -n "$(find "$OTA_BRANCHES" -mmin +1440 2>/dev/null)" ]; then
    ota_branches_fetch || return 1
  fi
  sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$OTA_BRANCHES" |
    grep -E '^[0-9]+\.[0-9]+$' | sort -t. -k1,1nr -k2,2nr
}

ota_sf_branch_dir() {
  case "$1" in
    11.*) printf '7.x' ;;
    12.0) printf '8.x' ;;
    12.*) printf '8.x' ;;
    13.*) printf '9.x' ;;
    14.*) printf '10.x' ;;
    15.*) printf '11.x' ;;
    16.*) printf '12.x' ;;
    17.*) printf '13.x' ;;
    *) return 1 ;;
  esac
}

ota_sf_size() {
  curl -fsSIL --connect-timeout 10 --max-time 40 "$1" 2>/dev/null |
    awk 'BEGIN{IGNORECASE=1} /^[Cc]ontent-[Ll]ength:/ {v=$2} END{gsub(/[^0-9]/,"",v); printf "%s", v}'
}

ota_sf_entries() {
  DEV="$1"
  BR="$2"
  DIRSF=$(ota_sf_branch_dir "$BR") || return 0
  URL="https://sourceforge.net/projects/crdroid/files/$DEV/$DIRSF/"
  curl -fLsS --connect-timeout 10 --max-time 40 "$URL" 2>/dev/null || return 0
}

ota_fetch() {
  DEV="$1"
  WANT="${2:-}"
  [ -n "$DEV" ] || DEV=$(ota_device) || return 1
  DEV=$(ota_safe "$(printf '%s' "$DEV" | tr 'A-Z' 'a-z')")
  [ -n "$DEV" ] || return 1
  mkdir -p "$ROOT" || return 1
  ALL_BRS=$(ota_branches) || return 1
  [ -n "$ALL_BRS" ] || return 1
  if [ -n "$WANT" ]; then
    WANT=$(ota_safe "$WANT")
    case "$WANT" in
      *.*) BRS=$(printf '%s\n' "$ALL_BRS" | grep -x "$WANT") ;;
      *) BRS="$ALL_BRS" ;;
    esac
    [ -n "$BRS" ] || BRS="$ALL_BRS"
  else
    BRS="$ALL_BRS"
  fi
  rm -f "$OTA_CACHE.tmp" "$OTA_BRANCH_TMP" 2>/dev/null
  printf '{\n  "response": [\n' > "$OTA_CACHE.tmp" || return 1
  FIRST=1
  FOUND=0
  for BR in $BRS; do
    URL="https://raw.githubusercontent.com/crdroidandroid/android_vendor_crDroidOTA/$BR/$DEV.json"
    curl -fLsS --connect-timeout 10 --max-time 40 -o "$OTA_BRANCH_TMP" "$URL" 2>/dev/null || continue
    [ -s "$OTA_BRANCH_TMP" ] || continue
    grep -q '"response"' "$OTA_BRANCH_TMP" || continue
    ENTRIES=$(awk '
      /"response"[[:space:]]*:/ { inside=1; next }
      inside && /^[[:space:]]*\]/ { exit }
      inside { print }
    ' "$OTA_BRANCH_TMP")
    [ -n "$ENTRIES" ] || continue
    if [ "$FIRST" -eq 0 ]; then printf ',\n' >> "$OTA_CACHE.tmp"; fi
    printf '%s\n' "$ENTRIES" >> "$OTA_CACHE.tmp"
    FIRST=0
    FOUND=$((FOUND + 1))
  done
  [ "$FOUND" -gt 0 ] || { rm -f "$OTA_CACHE.tmp"; return 1; }
  # --- add SourceForge-only builds not announced in the official JSON -------
  for BR in $BRS; do
    HTML=$(ota_sf_entries "$DEV" "$BR") || continue
    [ -n "$HTML" ] || continue
    printf '%s' "$HTML" | awk '
      function clean(s) { gsub(/\\"/, "\"", s); return s }
      {
        line = $0
        while (match(line, /"name":"crDroidAndroid-[^"]+\.zip"/)) {
          t = substr(line, RSTART+8, RLENGTH-9); t = clean(t)
          rest = substr(line, RSTART+RLENGTH)
          if (match(rest, /"sha256":"[a-f0-9]{64}"/)) {
            h = substr(rest, RSTART+10, RLENGTH-11)
            printf "%s|%s\n", t, h
          }
          line = rest
        }
      }
    ' | while IFS='|' read -r SF_NAME SF_HASH; do
      [ -n "$SF_NAME" ] && [ -n "$SF_HASH" ] || continue
      grep -q "\"$SF_NAME\"" "$OTA_CACHE.tmp" && continue
      SF_DIR=$(ota_sf_branch_dir "$BR") || continue
      SF_URL="https://sourceforge.net/projects/crdroid/files/$DEV/$SF_DIR/$SF_NAME/download"
      SZ=$(ota_sf_size "$SF_URL")
      case "$SZ" in ''|*[!0-9]*) continue ;; esac
      VER=$(printf '%s' "$SF_NAME" | sed -n 's/.*-v\([0-9][0-9.]*\).zip/\1/p')
      printf ',\n' >> "$OTA_CACHE.tmp"
      printf '    {\n      "maintainer": "SourceForge",\n      "filename": "%s",\n      "download": "%s",\n      "sha256": "%s",\n      "size": %s,\n      "version": "%s",\n      "buildtype": "SourceForge"\n    }' \
        "$SF_NAME" "$SF_URL" "$SF_HASH" "$SZ" "$VER" >> "$OTA_CACHE.tmp"
      FOUND=$((FOUND + 1))
    done
  done
  printf '  ]\n}\n' >> "$OTA_CACHE.tmp" || return 1
  mv -f "$OTA_CACHE.tmp" "$OTA_CACHE" || return 1
  printf '%s' "$WANT" > "$OTA_BRANCH_SEL" 2>/dev/null
  printf '%s' "$DEV" > "$OTA_SELECTED" 2>/dev/null
}

ota_fetch_busy() {
  ST="$1"
  [ -f "$ST" ] || return 1
  grep -q '^STATE=running' "$ST" 2>/dev/null || return 1
  PID=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$ST" 2>/dev/null)
  [ -n "$PID" ] || return 1
  kill -0 "$PID" 2>/dev/null
}

ota_fetch_state() {
  ST="$1"
  [ -f "$ST" ] || { printf 'STATE=idle DETAIL=idle\n'; return 0; }
  if ota_fetch_busy "$ST"; then
    cat "$ST"
  elif grep -q '^STATE=running' "$ST" 2>/dev/null; then
    printf 'STATE=failed DETAIL=STALE\n'
  else
    cat "$ST"
  fi
}

ota_fetch_worker() {
  DEV="$1"
  WANT="$2"
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=running DETAIL=starting PID=%s\n' "$$" > "$OTA_FETCH_STATE" 2>/dev/null
  if ota_fetch "$DEV" "$WANT"; then
    printf 'STATE=done DETAIL=ok PID=%s\n' "$$" > "$OTA_FETCH_STATE" 2>/dev/null
  else
    printf 'STATE=failed DETAIL=OTA_FETCH_FAILED PID=%s\n' "$$" > "$OTA_FETCH_STATE" 2>/dev/null
  fi
}

ota_devices_fetch() {
  CH=$(ota_channel) || return 1
  URL="https://api.github.com/repos/crdroidandroid/android_vendor_crDroidOTA/contents/?ref=$CH"
  mkdir -p "$ROOT" || return 1
  rm -f "$OTA_DEVICES.tmp" 2>/dev/null
  curl -fLsS -H 'Accept: application/vnd.github+json' --connect-timeout 15 \
    --max-time 90 -o "$OTA_DEVICES.tmp" "$URL" || return 1
  [ -s "$OTA_DEVICES.tmp" ] || return 1
  grep -q '"name"' "$OTA_DEVICES.tmp" || return 1
  mv -f "$OTA_DEVICES.tmp" "$OTA_DEVICES" || return 1
}

ota_count() {
  [ -f "$OTA_CACHE" ] || return 1
  grep -c '"filename"' "$OTA_CACHE" 2>/dev/null
}

ota_str() {
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$OTA_CACHE" \
    | sed -n "${1}p"
}

ota_num() {
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$OTA_CACHE" \
    | sed -n "${1}p"
}

ota_busy() {
  [ -f "$OTA_STATE" ] || return 1
  grep -q '^STATE=running' "$OTA_STATE" || return 1
  [ -f "$OTA_PARTS/worker.pid" ] || return 1
  kill -0 "$(cat "$OTA_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
}

ota_status() {
  [ -n "$DIR" ] || return 1
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=%s PCT=%s GOT=%s TOTAL=%s NAME=%s DETAIL=%s\n' \
    "$1" "${2:-0}" "${3:-0}" "${4:-0}" "$(ota_safe "${5:-none}")" \
    "$(ota_safe "${6:-idle}")" > "$OTA_STATE.tmp" 2>/dev/null || return 1
  mv -f "$OTA_STATE.tmp" "$OTA_STATE" 2>/dev/null
}

ota_worker() {
  U="$1" F="$2" H="$3" Z="$4" T="$5" N="$6"
  mkdir -p "$OTA_PARTS" 2>/dev/null || return 1
  printf '%s\n' "$$" > "$OTA_PARTS/worker.pid"
  rm -f "$OTA_PARTS"/* 2>/dev/null
  printf '%s\n' "$$" > "$OTA_PARTS/worker.pid"
  ota_status running 0 0 "$Z" "$N" starting || return 1
  case "$T" in ''|*[!0-9]*) T=4 ;; esac
  [ "$T" -ge 1 ] 2>/dev/null && [ "$T" -le 16 ] 2>/dev/null || T=4
  CHUNK=$(((Z + T - 1) / T))
  I=0
  START=0
  while [ "$I" -lt "$T" ] && [ "$START" -lt "$Z" ]; do
    END=$((START + CHUNK - 1))
    [ "$END" -ge "$Z" ] && END=$((Z - 1))
    curl -fLsS --retry 5 --retry-delay 2 --connect-timeout 20 \
      -r "$START-$END" -o "$OTA_PARTS/part.$I" \
      -w '%{http_code}' "$U" > "$OTA_PARTS/code.$I" 2> "$OTA_PARTS/log.$I" &
    printf '%s\n' "$!" > "$OTA_PARTS/pid.$I"
    printf '%s %s\n' "$START" "$END" > "$OTA_PARTS/range.$I"
    START=$((END + 1))
    I=$((I + 1))
  done
  R=$I
  while :; do
    ALIVE=0
    J=0
    while [ "$J" -lt "$R" ]; do
      if [ -f "$OTA_PARTS/pid.$J" ] &&
         kill -0 "$(cat "$OTA_PARTS/pid.$J" 2>/dev/null)" 2>/dev/null; then
        ALIVE=1
      fi
      J=$((J + 1))
    done
    GOT=0
    J=0
    while [ "$J" -lt "$R" ]; do
      S=$(stat -c %s "$OTA_PARTS/part.$J" 2>/dev/null)
      [ -n "$S" ] && GOT=$((GOT + S))
      J=$((J + 1))
    done
    PCT=$(awk -v g="$GOT" -v z="$Z" 'BEGIN {
      p = (z > 0) ? (g * 100 / z) : 0
      if (p > 100) p = 100
      printf "%d", p
    }')
    ota_status running "$PCT" "$GOT" "$Z" "$N" ranges
    [ "$ALIVE" -eq 0 ] && break
    sleep 1
  done
  wait 2>/dev/null
  J=0
  while [ "$J" -lt "$R" ]; do
    C=$(cat "$OTA_PARTS/code.$J" 2>/dev/null)
    case "$C" in
      206) ;;
      200) [ "$R" -eq 1 ] || {
        # Some mirrors ignore Range and answer 200 with the full file.
        # Retry once as a single stream before giving up.
        if [ "$T" -gt 1 ] && [ "${7:-0}" != 1 ]; then
          rm -rf "$OTA_PARTS" 2>/dev/null
          ota_worker "$U" "$F" "$H" "$Z" 1 "$N" 1
          return $?
        fi
        ota_fail_status BAD_RANGE "$N" "$Z"
        return 1
      } ;;
      *) ota_fail_status "HTTP_${C:-none}" "$N" "$Z"; return 1 ;;
    esac
    read -r A B < "$OTA_PARTS/range.$J"
    WANT=$((B - A + 1))
    S=$(stat -c %s "$OTA_PARTS/part.$J" 2>/dev/null)
    [ "$S" = "$WANT" ] || { ota_fail_status PART_SIZE "$N" "$Z"; return 1; }
    J=$((J + 1))
  done
  rm -f "$F.tmp" 2>/dev/null
  : > "$F.tmp" || return 1
  J=0
  while [ "$J" -lt "$R" ]; do
    cat "$OTA_PARTS/part.$J" >> "$F.tmp" || return 1
    J=$((J + 1))
  done
  S=$(stat -c %s "$F.tmp" 2>/dev/null)
  [ "$S" = "$Z" ] || { ota_fail_size "$N" "$Z"; return 1; }
  G=$(sha256sum "$F.tmp" 2>/dev/null | cut -d' ' -f1)
  [ "$G" = "$H" ] || { ota_fail_hash "$N" "$Z"; return 1; }
  mv -f "$F.tmp" "$F" || return 1
  rm -rf "$OTA_PARTS" 2>/dev/null
  ota_status done 100 "$Z" "$Z" "$N" sha256_ok
}

ota_fail_size() {
  ota_fail_status SIZE_MISMATCH "$1" "$2"
}

ota_fail_hash() {
  ota_fail_status HASH_MISMATCH "$1" "$2"
}

# --- LineageOS OTA downloader (same engine, official updater API) -------------
LOS_DEVICES="$ROOT/los-devices.json"
LOS_CACHE="$ROOT/los.json"
LOS_BRANCH_TMP="$ROOT/.los-branch.json"
LOS_SELECTED="$ROOT/los-device"
LOS_BRANCH_SEL="$ROOT/los-branch-sel"
LOS_FETCH_STATE="$DIR/.los-fetch-status"
LOS_STATE="$DIR/.los-ota-status"
LOS_PARTS="$DIR/.los-parts"

los_devices_fetch() {
  URL="https://download.lineageos.org/api/v1/devices"
  mkdir -p "$ROOT" || return 1
  rm -f "$LOS_DEVICES.tmp" 2>/dev/null
  curl -fLsS --connect-timeout 15 --max-time 90 -o "$LOS_DEVICES.tmp" "$URL" || return 1
  [ -s "$LOS_DEVICES.tmp" ] || return 1
  grep -q '{' "$LOS_DEVICES.tmp" || return 1
  mv -f "$LOS_DEVICES.tmp" "$LOS_DEVICES" || return 1
}

los_versions() {
  if [ ! -s "$LOS_DEVICES" ] || [ -n "$(find "$LOS_DEVICES" -mmin +1440 2>/dev/null)" ]; then
    los_devices_fetch || return 1
  fi
  tr '{},' '\n' < "$LOS_DEVICES" \
    | sed -n 's/^"\([0-9][0-9.]*\)"[[:space:]]*:.*/\1/p' \
    | sort -t. -k1,1nr -k2,2nr
}

los_devices_for() {
  VER="$1"
  [ ! -s "$LOS_DEVICES" ] && los_devices_fetch || true
  awk -v v="$VER" '
    {
      p = index($0, "\"" v "\":[");
      if (!p) exit;
      rest = substr($0, p + length(v) + 4);
      e = index(rest, "]");
      arr = substr(rest, 1, e - 1);
      n = split(arr, a, ",");
      for (i = 1; i <= n; i++) {
        gsub(/"/, "", a[i]);
        if (a[i] != "") print a[i]
      }
    }
  ' "$LOS_DEVICES"
}

los_fetch() {
  DEV="$1"
  WANT="$2"
  [ -n "$DEV" ] || return 1
  DEV=$(ota_safe "$DEV")
  [ -n "$DEV" ] || return 1
  mkdir -p "$ROOT" || return 1
  VERS=$(los_versions) || return 1
  [ -n "$VERS" ] || return 1
  if [ -n "$WANT" ]; then
    SELV=$(printf '%s\n' "$VERS" | grep -x "$WANT")
    [ -n "$SELV" ] && VERS="$SELV"
  fi
  rm -f "$LOS_CACHE.tmp" "$LOS_BRANCH_TMP" 2>/dev/null
  printf '{\n  "response": [\n' > "$LOS_CACHE.tmp" || return 1
  FIRST=1
  FOUND=0
  for VER in $VERS; do
    URL="https://download.lineageos.org/api/v1/$DEV/nightly/0?version=$VER"
    curl -fLsS --connect-timeout 10 --max-time 40 -o "$LOS_BRANCH_TMP" "$URL" 2>/dev/null || continue
    [ -s "$LOS_BRANCH_TMP" ] || continue
    grep -q '"filename"' "$LOS_BRANCH_TMP" || continue
    tr '{' '\n' < "$LOS_BRANCH_TMP" | awk '
      BEGIN { n = 0 }
      /"filename"[[:space:]]*:/ {
        f=""; u=""; h=""; z=""; v=""
        if (match($0, /"filename"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
          f=substr($0, RSTART, RLENGTH)
          sub(/^"filename"[[:space:]]*:[[:space:]]*"/, "", f)
          sub(/"$/, "", f)
        }
        if (match($0, /"url"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
          u=substr($0, RSTART, RLENGTH)
          sub(/^"url"[[:space:]]*:[[:space:]]*"/, "", u)
          sub(/"$/, "", u)
        }
        if (match($0, /"id"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
          h=substr($0, RSTART, RLENGTH)
          sub(/^"id"[[:space:]]*:[[:space:]]*"/, "", h)
          sub(/"$/, "", h)
        }
        if (match($0, /"size"[[:space:]]*:[[:space:]]*[0-9]+/)) {
          z=substr($0, RSTART, RLENGTH)
          sub(/^"size"[[:space:]]*:[[:space:]]*/, "", z)
        }
        if (match($0, /"version"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
          v=substr($0, RSTART, RLENGTH)
          sub(/^"version"[[:space:]]*:[[:space:]]*"/, "", v)
          sub(/"$/, "", v)
        }
        if (f!="" && u!="" && length(h)==64 && z!="") {
          if (n++ > 0) printf ",\n"
          printf "    {\"filename\":\"%s\",\"download\":\"%s\",\"sha256\":\"%s\",\"size\":%s,\"version\":\"%s\",\"buildtype\":\"LineageOS\"}\n", f, u, h, z, v
        }
      }
    ' > "$LOS_BRANCH_TMP.out"
    [ -s "$LOS_BRANCH_TMP.out" ] || continue
    if [ "$FIRST" -eq 0 ]; then printf ',\n' >> "$LOS_CACHE.tmp"; fi
    cat "$LOS_BRANCH_TMP.out" >> "$LOS_CACHE.tmp"
    FIRST=0
    FOUND=$((FOUND + 1))
  done
  rm -f "$LOS_BRANCH_TMP.out" 2>/dev/null
  [ "$FOUND" -gt 0 ] || { rm -f "$LOS_CACHE.tmp"; return 1; }
  printf '  ]\n}\n' >> "$LOS_CACHE.tmp" || return 1
  mv -f "$LOS_CACHE.tmp" "$LOS_CACHE" || return 1
  printf '%s' "$WANT" > "$LOS_BRANCH_SEL" 2>/dev/null
  printf '%s' "$DEV" > "$LOS_SELECTED" 2>/dev/null
}

los_fetch_worker() {
  DEV="$1"; WANT="$2"
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=running DETAIL=starting PID=%s\n' "$$" > "$LOS_FETCH_STATE" 2>/dev/null
  if los_fetch "$DEV" "$WANT"; then
    printf 'STATE=done DETAIL=ok PID=%s\n' "$$" > "$LOS_FETCH_STATE" 2>/dev/null
  else
    printf 'STATE=failed DETAIL=OTA_FETCH_FAILED PID=%s\n' "$$" > "$LOS_FETCH_STATE" 2>/dev/null
  fi
}

los_status() {
  [ -n "$DIR" ] || return 1
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=%s PCT=%s GOT=%s TOTAL=%s NAME=%s DETAIL=%s\n' \
    "$1" "${2:-0}" "${3:-0}" "${4:-0}" "$(ota_safe "${5:-none}")" \
    "$(ota_safe "${6:-idle}")" > "$LOS_STATE.tmp" 2>/dev/null || return 1
  mv -f "$LOS_STATE.tmp" "$LOS_STATE" 2>/dev/null
}

los_busy() {
  [ -f "$LOS_STATE" ] || return 1
  grep -q '^STATE=running' "$LOS_STATE" || return 1
  [ -f "$LOS_PARTS/worker.pid" ] || return 1
  kill -0 "$(cat "$LOS_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
}

los_worker() {
  OTA_STATE="$LOS_STATE" OTA_PARTS="$LOS_PARTS" ota_worker "$@"
}

los_count() {
  [ -f "$LOS_CACHE" ] || return 1
  grep -c '"filename"' "$LOS_CACHE" 2>/dev/null
}

los_str() {
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$LOS_CACHE" \
    | sed -n "${1}p"
}

los_num() {
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p" "$LOS_CACHE" \
    | sed -n "${1}p"
}

recovery_hook_state() {
  # Check a pending restore script before inspecting the recovery image. If
  # its old slot is hard-coded, this alone is enough to offer the updater,
  # even on devices where magiskboot cannot unpack the active recovery.
  if [ -f /data/unencrypted/rdes-pending ]; then
    _RESTORE=/data/unencrypted/rdes-restore.sh
    if [ ! -f "$_RESTORE" ]; then _RESTORE=/data/cache/rdes-restore.sh; fi
    if [ ! -f "$_RESTORE" ] \
       || ! grep -q 'getprop ro.boot.slot_suffix' "$_RESTORE" \
       || ! grep -q 'androidboot.slot_suffix=' "$_RESTORE" \
       || ! grep -q 'boot[$]S' "$_RESTORE"; then
      printf 'no'
      return
    fi
  fi

  _S=$(slot)
  case "$_S" in _a|a) _S=a ;; _b|b) _S=b ;; *) printf 'unknown'; return ;; esac
  _P=/dev/block/by-name/recovery_$_S
  [ -e "$_P" ] || { printf 'unknown'; return; }

  _T=$ROOT/.hook-check.$$
  mkdir -p "$_T" 2>/dev/null || { printf 'unknown'; return; }
  _MB=
  if command -v magiskboot >/dev/null 2>&1; then _MB=$(command -v magiskboot); else
    for _C in /data/adb/ap/bin/magiskboot /data/adb/magisk/magiskboot \
             /data/adb/ksu/bin/magiskboot /data/adb/ksud/magiskboot /data/adb/modules/*/tools/magiskboot; do
      [ -x "$_C" ] && { _MB=$_C; break; }
    done
  fi
  # Match patch-orangefox.sh: some APatch releases ship magiskboot inside
  # the app APK's extracted lib directory rather than at a fixed data path.
  if [ -z "$_MB" ]; then
    _SRC=$(find /data/app -name libmagiskboot.so 2>/dev/null | head -1)
    if [ -n "$_SRC" ] && cp "$_SRC" "$_T/magiskboot" 2>/dev/null; then
      chmod 0755 "$_T/magiskboot" 2>/dev/null
      _MB=$_T/magiskboot
    fi
  fi
  if [ -z "$_MB" ]; then
    rm -rf "$_T" 2>/dev/null
    printf 'unknown'
    return
  fi
  if ! dd if="$_P" of="$_T/recovery.img" bs=4M 2>/dev/null \
      || ! magic_ok "$_T/recovery.img" \
      || ! (cd "$_T" && "$_MB" unpack -h recovery.img >/dev/null 2>&1); then
    rm -rf "$_T" 2>/dev/null
    printf 'unknown'
    return
  fi

  _EARLY=no
  _POST=no
  _FOUND=no
  for _R in "$_T"/ramdisk.cpio "$_T"/ramdisk.cpio.*; do
    [ -f "$_R" ] || continue
    _FOUND=yes
    if (cd "$_T" && "$_MB" cpio "$_R" "extract system/bin/runatboot.sh runatboot.sh" >/dev/null 2>&1) \
        && grep -q 'rdes-restore.sh pre' "$_T/runatboot.sh" 2>/dev/null; then
      _EARLY=yes
    fi
    if (cd "$_T" && "$_MB" cpio "$_R" "extract system/bin/postrecoveryboot.sh postrecoveryboot.sh" >/dev/null 2>&1) \
        && grep -q 'rdes-restore.sh post' "$_T/postrecoveryboot.sh" 2>/dev/null; then
      _POST=yes
    fi
  done
  rm -rf "$_T" 2>/dev/null

  if [ "$_FOUND" = no ]; then
    printf 'unknown'
  elif [ "$_EARLY" = no ] || [ "$_POST" = no ]; then
    printf 'no'
  else
    printf 'yes'
  fi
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

  hook-update)
    SCRIPT=$MODDIR/tools/patch-orangefox.sh
    [ -f "$SCRIPT" ] || { say "ERROR: Hook-Updater fehlt: $SCRIPT"; exit 1; }
    OUT=$(sh "$SCRIPT" 2>&1) || {
      LAST=$(printf '%s\n' "$OUT" | tail -1)
      say "ERROR: ${LAST:-OrangeFox-Hook konnte nicht aktualisiert werden.}"
      exit 1
    }
    if [ -f /data/unencrypted/rdes-pending ]; then
      restore_script_update || exit 1
    fi
    say "OK_HOOK_UPDATED"
    ;;

  restore-script-update)
    restore_script_update || exit 1
    say "OK_HOOK_UPDATED"
    ;;

  hook-update-worker)
    case "$2" in
      hook-update|restore-script-update) hook_update_worker "$2" || exit 1 ;;
      *) say 'ERROR: Ungueltiger Hook-Auftrag.'; exit 1 ;;
    esac
    ;;

  hook-update-start)
    case "$2" in
      hook-update|restore-script-update) _TASK=$2 ;;
      *) say 'ERROR: Ungueltiger Hook-Auftrag.'; exit 1 ;;
    esac
    mkdir -p "$ROOT" 2>/dev/null || { say 'ERROR: Statusordner konnte nicht erstellt werden.'; exit 1; }
    if hook_update_busy; then say 'RUNNING=1'; exit 0; fi
    command -v setsid >/dev/null 2>&1 || { say 'ERROR: setsid fehlt.'; exit 1; }
    rm -f "$HOOK_UPDATE_STATE" "$HOOK_UPDATE_LOG" 2>/dev/null
    setsid sh "$0" hook-update-worker "$_TASK" </dev/null >/dev/null 2>&1 &
    say 'STARTED=1'
    ;;

  hook-update-status)
    hook_update_status
    ;;

  hook-update-result)
    [ -s "$HOOK_UPDATE_LOG" ] && cat "$HOOK_UPDATE_LOG" || say 'ERROR: Kein Ergebnis des Hook-Auftrags vorhanden.'
    ;;

  doctor)
    # Read-only pre-flight check. Nothing is written or flashed here.
    OFHOOK=$(recovery_hook_state)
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
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} SLOT_OK=$SOK DEV_OK=$DOK BOOT_STATE=$BP BOOT_MAGIC=$BM OFF_MAGIC=$OM ON_MAGIC=$NM STAGED=${ST} STAGED_MAGIC=$SM PENDING=$PEND HOOK=$HOOK RECOVERY_HOOK=$OFHOOK ORS_WRITABLE=$OW ENCRYPTED=$ENC HASH_TOOL=$HT BOOT_SHA=$BH ON_SHA=$NH OFF_SHA=$OH STAGED_SHA=$SH EXPECTED=$EXPECT RESTORE_MATCH=$RM BOOT_MATCH=$BMAT BOOT_VS_STAGED=$BSM SELINUX_MODE=$SMODE SELINUX_BOOT=$SBOOT SELINUX_ARG=$SARG KB_XML_OK=$XOK KB_TARGET_OK=$TOK KB_PIF_OK=$POK CRDROID=$CRD"
    ;;

  play-reset)
    play_reset || exit 1
    ;;

  crdroid)
    if crdroid_detected; then say "CRDROID=yes"; else say "CRDROID=no"; fi
    ;;

  clear-staged)
    # Only remove the staged restore copy. A pending OrangeFox restore must
    # never be invalidated by this action.
    if [ -f /data/unencrypted/rdes-pending ]; then
      say "ERROR: pending restore active"
      exit 1
    fi
    rm -f /data/unencrypted/rdes-on.img /data/cache/rdes-on.img 2>/dev/null
    say "OK_CLEAR_STAGED"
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

  payload-src)
    say "SOURCES=$(payload_sources)"
    ;;

  payload-list)
    [ -n "$2" ] || payload_fail "SOURCE_MISSING"
    P=$(payload_resolve "$2") || payload_fail "SOURCE_INVALID"
    OUT=$("$PD" list "$P" 2>&1) || payload_fail "$(printf '%s\n' "$OUT" | tail -n 1)"
    NAMES=$(printf '%s\n' "$OUT" | sed -n 's/^PARTITION=//p' | paste -sd, -)
    COUNT=$(printf '%s\n' "$OUT" | sed -n 's/^PARTITIONS=//p')
    [ -n "$NAMES" ] || payload_fail "NO_PARTITIONS"
    say "COUNT=$COUNT PARTITIONS=$NAMES"
    ;;

  ota-worker)
    ota_worker "$2" "$3" "$4" "$5" "$6" "$7" || exit 1
    ;;

  ota-fetch-worker)
    ota_fetch_worker "$2" "$3" || exit 1
    ;;

  ota-status)
    if [ -f "$OTA_STATE" ]; then
      cat "$OTA_STATE"
    else
      say "STATE=idle PCT=0 GOT=0 TOTAL=0 NAME=none DETAIL=idle"
    fi
    ;;

  ota-device)
    D=$(ota_device 2>/dev/null) || D=
    say "DEVICE=${D:-none}"
    ;;

  ota-devices)
    if [ ! -s "$OTA_DEVICES" ] || [ -n "$(find "$OTA_DEVICES" -mmin +1440 2>/dev/null)" ]; then
      ota_devices_fetch || ota_fail "OTA_DEVICES_FAILED"
    fi
    C=$(grep -c '"name":.*\.json"' "$OTA_DEVICES" 2>/dev/null)
    [ -s "$OTA_DEVICES" ] || ota_fail "OTA_ENCODE_FAILED"
    D=$(ota_device 2>/dev/null) || D=none
    printf 'COUNT=%s CURRENT=%s CHANNEL=%s JSON=' \
      "${C:-0}" "${D:-none}" "$(ota_channel)"
    base64 -w0 "$OTA_DEVICES" || ota_fail "OTA_ENCODE_FAILED"
    printf '\n'
    ;;

  ota-branches)
    printf 'CURRENT=%s BRANCHES=%s\n' "$(ota_channel)" "$(ota_branches | paste -sd, -)"
    ;;

  ota-fetch-start)
    DEV="$2"
    WANT="$3"
    if ota_fetch_busy "$OTA_FETCH_STATE"; then ota_fail "OTA_FETCH_BUSY"; fi
    rm -f "$OTA_FETCH_STATE" 2>/dev/null
    setsid sh "$0" ota-fetch-worker "$DEV" "$WANT" </dev/null >/dev/null 2>&1 &
    say "STARTED=1"
    ;;

  ota-fetch-status)
    say "$(ota_fetch_state "$OTA_FETCH_STATE")"
    ;;

  ota-list)
    DEV="$2"
    WANT="$3"
    if [ -n "$DEV" ]; then
      SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
      CUR=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$OTA_CACHE" ]; then
        ota_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    elif [ ! -f "$OTA_CACHE" ]; then
      ota_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(ota_count) || ota_fail "OTA_EMPTY"
    [ "${C:-0}" -gt 0 ] || ota_fail "OTA_EMPTY"
    B=$(base64 -w0 "$OTA_CACHE" 2>/dev/null) || ota_fail "OTA_ENCODE_FAILED"
    SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
    FILTER=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
    say "COUNT=$C DEVICE=${SEL:-none} CHANNEL=$(ota_channel) FILTER=${FILTER:-all} JSON=$B"
    ;;

  ota-download)
    E="${2:-1}"
    T="${3:-4}"
    DEV="$4"
    DEST=$(ota_target "$5") || ota_fail "BAD_TARGET"
    WANT="$6"
    case "$E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
    case "$T" in ''|*[!0-9]*) ota_fail "BAD_THREADS" ;; esac
    [ "$T" -ge 1 ] && [ "$T" -le 16 ] || ota_fail "BAD_THREADS"
    if [ -n "$DEV" ]; then
      DEV=$(ota_safe "$(printf '%s' "$DEV" | tr 'A-Z' 'a-z')")
      SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
      CUR=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$OTA_CACHE" ]; then
        ota_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    else
      [ -f "$OTA_CACHE" ] || ota_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(ota_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    F=$(ota_str "$E" filename)
    U=$(ota_str "$E" download)
    H=$(ota_str "$E" sha256)
    Z=$(ota_num "$E" size)
    [ -n "$F" ] && [ -n "$U" ] && [ -n "$H" ] && [ -n "$Z" ] || ota_fail "OTA_BAD_ENTRY"
    F=$(ota_safe "${F##*/}")
    [ -n "$F" ] || ota_fail "OTA_BAD_ENTRY"
    ota_busy && ota_fail "OTA_BUSY"
    mkdir -p "$DEST" "$DIR" "$OTA_PARTS" || ota_fail "DIR_FAILED"
    rm -rf "$OTA_PARTS" 2>/dev/null
    mkdir -p "$OTA_PARTS" || ota_fail "DIR_FAILED"
    ota_status running 0 0 "$Z" "$F" starting || ota_fail "DIR_FAILED"
    setsid sh "$0" ota-worker "$U" "$DEST/$F" "$H" "$Z" "$T" "$F" \
      </dev/null >/dev/null 2>&1 &
    say "STARTED=1 NAME=$F SIZE=$Z THREADS=$T FILE=$DEST/$F"
    ;;

  ota-verify)
    E="${2:-1}"
    DEV="$3"
    DEST=$(ota_target "$4") || ota_fail "BAD_TARGET"
    WANT="$5"
    case "$E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
    if [ -n "$DEV" ]; then
      DEV=$(ota_safe "$(printf '%s' "$DEV" | tr 'A-Z' 'a-z')")
      SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
      CUR=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$OTA_CACHE" ]; then
        ota_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    else
      [ -f "$OTA_CACHE" ] || ota_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(ota_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    verify_entry "$(ota_str "$E" filename)" "$(ota_str "$E" sha256)" \
      "$(ota_num "$E" size)" "$DEST"
    ;;

  ota-cancel)
    ota_busy || ota_fail "OTA_IDLE"
    for P in "$OTA_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$OTA_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    ota_status cancelled 0 0 0 none cancelled
    rm -rf "$OTA_PARTS" 2>/dev/null
    say "CANCELLED=1"
    ;;

  los-worker)
    los_worker "$2" "$3" "$4" "$5" "$6" "$7" || exit 1
    ;;

  los-fetch-worker)
    los_fetch_worker "$2" "$3" || exit 1
    ;;

  los-status)
    if [ -f "$LOS_STATE" ]; then
      cat "$LOS_STATE"
    else
      say "STATE=idle PCT=0 GOT=0 TOTAL=0 NAME=none DETAIL=idle"
    fi
    ;;

  los-devices)
    C=$(los_versions | paste -sd, -)
    D=$(ota_device 2>/dev/null) || D=none
    say "VERSIONS=$C CURRENT=$D"
    ;;

  los-device-list)
    VER="$2"
    [ -n "$VER" ] || VER=$(los_versions | head -1)
    DEVICES=$(los_devices_for "$VER" | paste -sd, -)
    D=$(los_device 2>/dev/null) || D=none
    say "VERSION=$VER CURRENT=$D DEVICES=$DEVICES"
    ;;

  los-fetch-start)
    DEV="$2"
    WANT="$3"
    if ota_fetch_busy "$LOS_FETCH_STATE"; then ota_fail "OTA_FETCH_BUSY"; fi
    rm -f "$LOS_FETCH_STATE" 2>/dev/null
    setsid sh "$0" los-fetch-worker "$DEV" "$WANT" </dev/null >/dev/null 2>&1 &
    say "STARTED=1"
    ;;

  los-fetch-status)
    say "$(ota_fetch_state "$LOS_FETCH_STATE")"
    ;;

  los-list)
    DEV="$2"
    WANT="$3"
    if [ -n "$DEV" ]; then
      SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
      CUR=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$LOS_CACHE" ]; then
        los_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    elif [ ! -f "$LOS_CACHE" ]; then
      los_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "${C:-0}" -gt 0 ] || ota_fail "OTA_EMPTY"
    B=$(base64 -w0 "$LOS_CACHE" 2>/dev/null) || ota_fail "OTA_ENCODE_FAILED"
    SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
    FILTER=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
    say "COUNT=$C DEVICE=${SEL:-none} CHANNEL=LineageOS FILTER=${FILTER:-all} JSON=$B"
    ;;

  los-download)
    E="${2:-1}"
    T="${3:-4}"
    DEV="$4"
    DEST=$(ota_target "$5") || ota_fail "BAD_TARGET"
    WANT="$6"
    case "$E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
    case "$T" in ''|*[!0-9]*) ota_fail "BAD_THREADS" ;; esac
    [ "$T" -ge 1 ] && [ "$T" -le 16 ] || ota_fail "BAD_THREADS"
    if [ -n "$DEV" ]; then
      DEV=$(ota_safe "$DEV")
      SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
      CUR=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$LOS_CACHE" ]; then
        los_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    else
      [ -f "$LOS_CACHE" ] || los_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    F=$(los_str "$E" filename)
    U=$(los_str "$E" download)
    H=$(los_str "$E" sha256)
    Z=$(los_num "$E" size)
    [ -n "$F" ] && [ -n "$U" ] && [ -n "$H" ] && [ -n "$Z" ] || ota_fail "OTA_BAD_ENTRY"
    F=$(ota_safe "${F##*/}")
    [ -n "$F" ] || ota_fail "OTA_BAD_ENTRY"
    los_busy && ota_fail "OTA_BUSY"
    mkdir -p "$DEST" "$DIR" "$LOS_PARTS" || ota_fail "DIR_FAILED"
    rm -rf "$LOS_PARTS" 2>/dev/null
    mkdir -p "$LOS_PARTS" || ota_fail "DIR_FAILED"
    los_status running 0 0 "$Z" "$F" starting || ota_fail "DIR_FAILED"
    setsid sh "$0" los-worker "$U" "$DEST/$F" "$H" "$Z" "$T" "$F" \
      </dev/null >/dev/null 2>&1 &
    say "STARTED=1 NAME=$F SIZE=$Z THREADS=$T FILE=$DEST/$F"
    ;;

  los-verify)
    E="${2:-1}"
    DEV="$3"
    DEST=$(ota_target "$4") || ota_fail "BAD_TARGET"
    WANT="$5"
    case "$E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
    if [ -n "$DEV" ]; then
      DEV=$(ota_safe "$DEV")
      SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
      CUR=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$LOS_CACHE" ]; then
        los_fetch "$DEV" "$WANT" || ota_fail "OTA_FETCH_FAILED"
      fi
    else
      [ -f "$LOS_CACHE" ] || los_fetch || ota_fail "OTA_FETCH_FAILED"
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    verify_entry "$(los_str "$E" filename)" "$(los_str "$E" sha256)" \
      "$(los_num "$E" size)" "$DEST"
    ;;

  los-cancel)
    los_busy || ota_fail "OTA_IDLE"
    for P in "$LOS_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$LOS_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    los_status cancelled 0 0 0 none cancelled
    rm -rf "$LOS_PARTS" 2>/dev/null
    say "CANCELLED=1"
    ;;

  payload-dump)
    [ -n "$2" ] || payload_fail "SOURCE_MISSING"
    [ -n "$3" ] || payload_fail "SELECTION_MISSING"
    SEL="$3"
    DEST=$(ota_target "$4") || payload_fail "BAD_TARGET"
    mkdir -p "$DEST" 2>/dev/null || payload_fail "DIR_FAILED"
    P=$(payload_resolve "$2") || payload_fail "SOURCE_INVALID"
    OUT=$("$PD" dump "$P" "$DEST" "$SEL" 2>&1) || payload_fail "$(printf '%s\n' "$OUT" | tail -n 1)"
    BAD=0
    FILES=
    for E in $(printf '%s\n' "$OUT" | sed -n 's/^EXPECTED=//p'); do
      N=${E%%:*}
      H=${E#*:}
      F="$DEST/$N.img"
      [ -f "$F" ] || { BAD=$((BAD + 1)); continue; }
      G=$(sha256sum "$F" 2>/dev/null | cut -d' ' -f1)
      [ "$G" = "$H" ] || BAD=$((BAD + 1))
      FILES="$FILES $N.img"
    done
    NDUMP=$(printf '%s\n' "$OUT" | sed -n 's/^DUMPED=//p')
    say "DUMPED=$NDUMP BAD=$BAD TARGET=$DEST FILES=$FILES"
    ;;

  *)
    say "usage: webui.sh status|prepare|disable|enable|doctor|restore|keybox-import|keybox-restore|play-reset|crdroid|dump-on|export|payload-src|payload-list|payload-dump|ota-device|ota-devices|ota-list|ota-download|ota-verify|ota-status|ota-cancel|ota-worker|los-download|los-verify|los-status|los-cancel|los-worker"
    exit 1
    ;;
esac
