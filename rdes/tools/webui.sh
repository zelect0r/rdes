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

# Escape a string for JSON output: JSON control characters are stripped, then
# backslashes and double quotes are escaped, so arbitrary filenames or catalog
# strings can never break out of the STATUS=ok JSON envelope.
_jsonesc() { printf '%s' "$1" | tr -d '\001-\011\013-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# Print a structured response: STATUS=ok JSON=<base64>
say_json() {
  _J=$(printf '%s' "$1" | base64 -w0 2>/dev/null)
  say "STATUS=ok JSON=$_J"
}

# Wrap a cached {"response":[...]} build list plus metadata into one
# STATUS=ok JSON record. The cache files written by ota_fetch/los_fetch always
# have the shape `{ "response": [ ...items... ] }`, so dropping the first two
# and last two lines yields the raw JSON item list verbatim (objects separated
# by commas), preserving every field the fetch stored.
say_ota_list() {
  _CACHE=$1
  _CNT=$2
  _DEV=$3
  _CH=$4
  _FILT=$5
  _ITEMS=$(sed -n '3,$p' "$_CACHE" | sed '$d' | sed '$d')
  _J='{"count":'$_CNT',"device":"'$(_jsonesc "$_DEV")'","channel":"'$(_jsonesc "$_CH")'","filter":"'$(_jsonesc "$_FILT")'","list":['
  _J="$_J$_ITEMS]}"
  say_json "$_J"
}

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
  if ! write_ors "$_ST" "$_B" no yes; then
    say 'ERROR: Restore-Script konnte nicht aktualisiert werden.'
    return 1
  fi
}

slot() {
  # The slot suffix cannot change while booted; cache it across actions so
  # repeated status/doctor calls avoid the getprop/cmdline reads. The cache is
  # keyed by boot id so a value from a previous boot can never be reused.
  _BTK="$(_boot_token)"
  _SSC="$(cache_get "slot-$_BTK" 300)" && { printf '%s' "$_SSC"; return 0; }
  SLOT=$(getprop ro.boot.slot_suffix 2>/dev/null)
  if [ -z "$SLOT" ]; then
    SLOT=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null \
      | grep '^androidboot.slot_suffix=' | head -1 | cut -d= -f2)
  fi
  case "$SLOT" in a|_a) SLOT=_a ;; b|_b) SLOT=_b ;; esac
  [ -n "$SLOT" ] && cache_set "slot-$_BTK" "$SLOT"
  printf '%s' "$SLOT"
}

_boot_token() {
  # Kernel boot id, stable per boot. Falls back to 0 (legacy single cache
  # key) when the proc node is not readable.
  if [ -z "$RDES_BOOT_TOKEN" ]; then
    RDES_BOOT_TOKEN=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    case "$RDES_BOOT_TOKEN" in ''|*[!A-Za-z0-9-]*) RDES_BOOT_TOKEN=0 ;; esac
  fi
  printf '%s' "$RDES_BOOT_TOKEN"
}

bootdev() {
  # Optional argument: a slot already resolved by the caller. Avoids a second
  # getprop/cmdline read in status/doctor, which need the slot as well.
  S=${1:-}
  if [ -z "$S" ]; then
    _BTK="$(_boot_token)"
    _BDC="$(cache_get "bootdev-$_BTK" 300)" && { printf '%s' "$_BDC"; return 0; }
    S=$(slot)
    [ -n "$S" ] && cache_set "bootdev-$_BTK" "/dev/block/by-name/boot$S"
  fi
  [ -n "$S" ] || return 1
  printf '/dev/block/by-name/boot%s' "$S"
}

off_image() {
  # Cached briefly: status/doctor call this repeatedly while the WebUI polls.
  _OIC="$(cache_get off_img 5)" && { printf '%s' "$_OIC"; return 0; }
  [ -f "$DIR/boot.img" ] && { cache_set off_img "$DIR/boot.img"; printf '%s' "$DIR/boot.img"; return; }
  [ -f "$MDIR/boot.img" ] && { cache_set off_img "$MDIR/boot.img"; printf '%s' "$MDIR/boot.img"; return; }
  [ -f "$ROOT/images/boot-off.img" ] && { cache_set off_img "$ROOT/images/boot-off.img"; printf '%s' "$ROOT/images/boot-off.img"; }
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
  # Cached briefly: status/doctor call this repeatedly while the WebUI polls.
  _ONC="$(cache_get on_img 5)" && { printf '%s' "$_ONC"; return 0; }
  _D=$(newest_dump)
  if [ -n "$_D" ]; then cache_set on_img "$_D"; printf '%s' "$_D"; return; fi
  for base in "$DIR" "$MDIR"; do
    for pat in $ON_PATTERNS; do
      for f in "$base"/$pat; do
        if [ -f "$f" ]; then cache_set on_img "$f"; printf '%s' "$f"; return; fi
      done
    done
  done
  if [ -f "$ROOT/images/boot-on.img" ]; then
    cache_set on_img "$ROOT/images/boot-on.img"
    printf '%s' "$ROOT/images/boot-on.img"
  fi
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
  dd if="$1" bs=8 count=1 2>/dev/null | LC_ALL=C grep -qF 'ANDROID!'
}

# ---- small file cache for read-only lookups --------------------------------
# Values live in $ROOT/.cache as plain files; freshness is decided by mtime
# against a TTL in seconds. Only positive results are ever cached, so a file
# that appears later is never hidden by an empty entry.
cache_file() { printf '%s' "$ROOT/.cache/$1"; }

cache_get() {
  # $1=key $2=ttl seconds. Prints the value, returns 0 on a fresh hit.
  _CF="$(cache_file "$1")"
  [ -f "$_CF" ] || return 1
  _MT=$(stat -c %Y "$_CF" 2>/dev/null); case "$_MT" in ''|*[!0-9]*) return 1 ;; esac
  _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) return 1 ;; esac
  [ $((_NOW - _MT)) -le "${2:-60}" ] || return 1
  cat "$_CF" 2>/dev/null
}

cache_set() {
  # $1=key $2=value. Writes atomically via tmp+mv.
  _CF="$(cache_file "$1")"
  mkdir -p -m 700 "${_CF%/*}" 2>/dev/null || return 1
  printf '%s\n' "$2" > "$_CF.tmp" 2>/dev/null || return 1
  mv -f "$_CF.tmp" "$_CF" 2>/dev/null
}

# ---- single-instance locks -------------------------------------------------
# mkdir-based locks with a PID file. A lock whose recorded PID is no longer
# alive is reclaimed, so a crashed action never blocks the UI forever.
lock_acquire() {
  # $1=name. Returns 0 when the lock is held by this shell.
  _LK="$ROOT/.lock-$1"
  if mkdir "$_LK" 2>/dev/null; then
    if ! printf '%s\n' "$$" > "$_LK/pid" 2>/dev/null; then
      rm -rf "$_LK" 2>/dev/null
      return 1
    fi
    return 0
  fi
  # Another process holds the lock directory. Never touch a lock whose recorded
  # PID is alive. A lock without a PID yet (freshly created between mkdir and
  # the pid write) is only reclaimed when it is older than 30 seconds, so a
  # live holder is never taken over.
  _LPID=$(cat "$_LK/pid" 2>/dev/null); case "$_LPID" in ''|*[!0-9]*) _LPID=0 ;; esac
  _LT=$(stat -c %Y "$_LK" 2>/dev/null); case "$_LT" in ''|*[!0-9]*) _LT=0 ;; esac
  _NW=$(date '+%s' 2>/dev/null); case "$_NW" in ''|*[!0-9]*) _NW=0 ;; esac
  # A lock directory created before the current boot is stale even when its
  # recorded PID now belongs to a live process (PID reuse after a reboot).
  _BOOTTS=0
  if [ "$_NW" -gt 0 ]; then
    _UP=$(cat /proc/uptime 2>/dev/null | cut -d' ' -f1 | cut -d. -f1)
    case "$_UP" in ''|*[!0-9]*) _UP=0 ;; esac
    [ "$_UP" -gt 0 ] && _BOOTTS=$((_NW - _UP))
  fi
  _FROMBEFORE=0
  [ "$_LT" -gt 0 ] && [ "$_BOOTTS" -gt 0 ] && [ "$_LT" -lt "$_BOOTTS" ] && _FROMBEFORE=1
  if [ "$_LPID" -gt 0 ] && [ "$_FROMBEFORE" = 0 ] && kill -0 "$_LPID" 2>/dev/null; then
    return 1
  fi
  # Dead, from a previous boot or uninitialized: claim atomically by renaming
  # the directory, so only one contender wins. The loser removes its own stale
  # copy and retries the mkdir later; no foreign lock is ever removed.
  if [ "$_LPID" -le 0 ] || [ "$_FROMBEFORE" = 1 ]; then
    if [ "$_FROMBEFORE" = 0 ] && [ "$_NW" -gt 0 ] && \
      { [ "$_LT" -le 0 ] || [ $((_NW - _LT)) -lt 30 ]; }; then
      return 1
    fi
  fi
  _STALE="$_LK.stale.$$"
  if mv "$_LK" "$_STALE" 2>/dev/null; then
    if mkdir "$_LK" 2>/dev/null; then
      _INODE=$(stat -c %i "$_LK" 2>/dev/null)
      # We own this new directory unless a contender stole it between mkdir and
      # here (mv-steal). Write the PID and verify we still hold the same
      # directory; never delete a foreign lock - back off and clean only our
      # own stale copy.
      if [ -n "$_INODE" ] && printf '%s\n' "$$" > "$_LK/pid" 2>/dev/null \
        && [ "$(stat -c %i "$_LK" 2>/dev/null)" = "$_INODE" ] \
        && [ "$(cat "$_LK/pid" 2>/dev/null)" = "$$" ]; then
        rm -rf "$_STALE" 2>/dev/null
        return 0
      fi
      # Do not rm -rf $_LK here: if we lost the race (mv-steal) the directory
      # may belong to another holder now. Only our own stale copy is removed.
      rm -rf "$_STALE" 2>/dev/null
      return 1
    fi
    rm -rf "$_STALE" 2>/dev/null
  fi
  return 1
}

lock_release() {
  _LK="$ROOT/.lock-$1"
  _P=$(cat "$_LK/pid" 2>/dev/null); case "$_P" in ''|*[!0-9]*) _P=0 ;; esac
  # Only remove the lock when we own it or its recorded PID is dead. Never
  # delete a foreign live lock (double ownership would leave the other holder
  # with a removed lock directory).
  if [ "$_P" = "$$" ] || ! kill -0 "$_P" 2>/dev/null; then
    rm -rf "$_LK" 2>/dev/null
  fi
  rm -rf "$ROOT/.lock-$1.stale."* 2>/dev/null
}

boot_is_patched() {
  # Optional argument: the boot device, so callers that already resolved it
  # skip another bootdev()/slot() lookup.
  B=${1:-$(bootdev)}
  [ -n "$B" ] && [ -e "$B" ] || return 1
  # Fixed-string search in the C locale: this scans the boot partition on a
  # stock image until the (absent) marker, so regex/locale overhead matters.
  LC_ALL=C grep -a -m1 -qF 'KernelPatch' "$B" 2>/dev/null
}

hash_file() {
  _HF=$(sha256sum "$1" 2>/dev/null)
  printf '%s' "${_HF%% *}"
}

# True when a basename is a recovery image candidate. The slot backups plus
# custom builds such as OrangeFox-R11.3-OPKONA-V33.img are accepted, so a
# recovery kept in the working folder is never invisible to the UI.
recovery_name_ok() {
  case "$1" in
    recovery_a.img|recovery_b.img) return 0 ;;
  esac
  _RN=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  case "$_RN" in
    *orangefox*.img|*ofox*.img|*twrp*.img|*recovery*.img) return 0 ;;
  esac
  return 1
}

# True when a file is a recovery candidate. The content scan decides first: a
# recognized boot image or kernel is never a recovery candidate, no matter how
# misleading its file name is. Then only OrangeFox/TWRP content passes
# (StockRecovery is too generic - a boot image can contain the string
# "recovery"). Finally, a name-based accept covers slot backups and custom
# builds whose content scan cannot produce a strong signature.
recovery_candidate_ok() {
  # Identify must succeed (Android magic) for a candidate; without it the file
  # is not even a valid Android image, so no name-based fallback applies.
  _ET=$(recovery_identify "$1" 2>/dev/null) || return 1
  [ "$_ET" = Boot ] && return 1
  case "$_ET" in
    OrangeFox|TWRP) return 0 ;;
    StockRecovery)
      # Slot backups are first-copy images of the stock recovery; their exact
      # names stay flashable. Any other file with stock recovery content is
      # refused, so a renamed image (e.g. a boot image) can never be flashed
      # as a recovery.
      case "${1##*/}" in
        recovery_a.img|recovery_b.img) return 0 ;;
      esac
      return 1 ;;
  esac
  recovery_name_ok "${1##*/}" && return 0
  return 1
}

# Validate a recovery path coming from the WebUI. Only the working folder is
# accepted, and the other slot's named backup is refused by the caller.
recovery_src_ok() {
  _RP=$1
  case "$_RP" in
    *..*|*'|'*|*';'*|*'&'*|*"'"*) return 1 ;;
  esac
  case "$_RP" in
    "$DIR"/*|"$MDIR"/*) ;;
    *) return 1 ;;
  esac
  [ -f "$_RP" ] || return 1
  recovery_candidate_ok "$_RP" || return 1
  return 0
}

# Compare the first SIZE bytes of a written partition with the source image.
# A silent short write or a wrong target then fails loudly instead of ending in
# an unbootable slot. Both files are around 100 MB, so one extra pass is cheap.
verify_write() {
  _VS=$1
  _VD=$2
  [ -f "$_VS" ] && [ -e "$_VD" ] || return 1
  _VZ=$(stat -c '%s' "$_VS" 2>/dev/null) || return 1
  case "$_VZ" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_VZ" -gt 0 ] || return 1
  _VW=$(hash_file "$_VS")
  [ -n "$_VW" ] || return 1
  _VB=$(( (_VZ + 1048575) / 1048576 ))
  _VG=$(dd if="$_VD" bs=1048576 count="$_VB" 2>/dev/null | head -c "$_VZ" | sha256sum 2>/dev/null)
  _VG=${_VG%% *}
  [ "$_VG" = "$_VW" ] || return 1
  printf '%s' "$_VW"
}

# Bounded audit trail for partition writes, readable after a failed flash.
sysupd_log() {
  mkdir -p "$ROOT" 2>/dev/null || return 0
  _LT=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  printf '%s %s\n' "$_LT" "$*" >> "$ROOT/sysupd-actions.log" 2>/dev/null
  _LN=$(wc -l < "$ROOT/sysupd-actions.log" 2>/dev/null)
  case "$_LN" in ''|*[!0-9]*) _LN=0 ;; esac
  if [ "$_LN" -gt 200 ]; then
    tail -n 100 "$ROOT/sysupd-actions.log" > "$ROOT/sysupd-actions.log.tmp" 2>/dev/null \
      && mv -f "$ROOT/sysupd-actions.log.tmp" "$ROOT/sysupd-actions.log" 2>/dev/null
  fi
  return 0
}

# Unified event timeline for important state changes and partition writes.
# One timestamp|type|message line per event, trimmed to the newest 200.
timeline_log() {
  mkdir -p "$ROOT" 2>/dev/null || return 0
  _LT=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  _TM=$(printf '%s' "$*" | tr '\n\r' '  ')
  printf '%s|%s\n' "$_LT" "$_TM" >> "$ROOT/timeline.log" 2>/dev/null
  _LN=$(wc -l < "$ROOT/timeline.log" 2>/dev/null)
  case "$_LN" in ''|*[!0-9]*) _LN=0 ;; esac
  if [ "$_LN" -gt 400 ]; then
    tail -n 200 "$ROOT/timeline.log" > "$ROOT/timeline.log.tmp" 2>/dev/null \
      && mv -f "$ROOT/timeline.log.tmp" "$ROOT/timeline.log" 2>/dev/null
  fi
  return 0
}

# The boot/recovery partitions are read-only at the block layer after an OTA
# (sysfs ro=1, visible as EPERM on write even for root). Clear the flag so
# the reflash can land. Best effort: the dd error capture reports the real
# failure when this cannot clear it.
blk_setrw() {
  _BD=$1
  [ -e "$_BD" ] || return 1
  blockdev --setrw "$_BD" 2>/dev/null || return 1
}

# Diagnostic hash with a size:mtime cache for regular files. Doctor otherwise
# re-reads every image on each run; block devices are always hashed directly.
sha_file_cached() {
  _SP=$1
  _SG=
  if [ -f "$_SP" ]; then
    _SG=$(stat -c '%s:%Y' "$_SP" 2>/dev/null)
    if [ -n "$_SG" ] && [ -f "$ROOT/.sha-cache" ]; then
      _SH=$(awk -F'\t' -v p="$_SP" -v s="$_SG" '$1 == p && $2 == s { print $3; exit }' "$ROOT/.sha-cache" 2>/dev/null)
      [ -n "$_SH" ] && { printf '%s' "$_SH"; return 0; }
    fi
  fi
  _SH=$(hash_file "$_SP")
  [ -n "$_SH" ] || { printf 'none'; return 0; }
  if [ -n "$_SG" ] && mkdir -p "$ROOT" 2>/dev/null; then
    {
      [ -f "$ROOT/.sha-cache" ] && awk -F'\t' -v p="$_SP" '$1 != p' "$ROOT/.sha-cache" 2>/dev/null
      printf '%s\t%s\t%s\n' "$_SP" "$_SG" "$_SH"
    } > "$ROOT/.sha-cache.tmp" 2>/dev/null \
      && mv -f "$ROOT/.sha-cache.tmp" "$ROOT/.sha-cache" 2>/dev/null \
      || rm -f "$ROOT/.sha-cache.tmp" 2>/dev/null
  fi
  printf '%s' "$_SH"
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
  _PRESERVE_PENDING=${4:-no}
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
  # If the ORS write fails, remove the pending marker so a failed disable never
  # leaves a staged restore that would re-enable root on the next recovery boot.
  printf 'cmd sh %s/rdes-restore.sh\nreboot\n' "$_U" > "$_ORS" 2>/dev/null || {
    # The refresh path must keep an already-pending restore armed; only the
    # disable flow may disarm it when the ORS write fails. Also drop any older
    # ORS file so a stale one cannot reboot the device into recovery later.
    [ "$_PRESERVE_PENDING" = yes ] || rm -f "$_U/rdes-pending" "$_ORS" 2>/dev/null
    return 1
  }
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
      _TMP=$_T.tmp.$$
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
  _KSC="$(cache_get kb_src 10)" && { printf '%s' "$_KSC"; return 0; }
  for _F in /data/adb/tricky_store/keybox.xml /data/adb/teesim/keybox.xml \
            "$MDIR/keybox.xml" "$DIR/keybox.xml"; do
    [ -s "$_F" ] || continue
    cache_set kb_src "$_F"
    printf '%s' "$_F"
    return 0
  done
  return 1
}

kb_patch_source() {
  _KPC="$(cache_get kb_patch_src 10)" && { printf '%s' "$_KPC"; return 0; }
  for _F in /data/adb/tricky_store/security_patch.txt \
            /data/adb/tricky_store/patch.txt; do
    [ -s "$_F" ] || continue
    cache_set kb_patch_src "$_F"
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
  _KFC="$(cache_get kb_pif_src 10)" && { printf '%s' "$_KFC"; return 0; }
  for _F in /data/adb/modules/playintegrityfix/custom.pif.json \
            /data/adb/modules/playintegrityfix/custom.pif.prop \
            /data/adb/modules/playintegrityfix/pif.json \
            /data/adb/modules/playintegrityfix/pif.prop \
            /data/adb/modules/integrity-box/config.meow \
            /data/adb/Box-Brain/PIF/custom-pif \
            "$MDIR/pif.json" "$DIR/pif.json" \
            "$MDIR/pif.prop" "$DIR/pif.prop"; do
    [ -s "$_F" ] || continue
    cache_set kb_pif_src "$_F"
    printf '%s' "$_F"
    return 0
  done
  return 1
}

kb_read_xml() {
  _X=$(awk '
    BEGIN { buf = "" }
    {
      sub(/\r$/, "")
      if (buf == "") {
        sub(/^[ \t]+/, "")
        if ($0 == "") next
        buf = $0
      } else {
        buf = buf "\n" $0
      }
    }
    END {
      sub(/[ \t\n]+$/, "", buf)
      printf "%s", buf
    }
  ' "$1" 2>/dev/null) || return 1
  _BOM=$(printf '\357\273\277')
  case "$_X" in "$_BOM"*) _X=${_X#"$_BOM"};; esac
  case "$_X" in \<*) ;; *) return 1;; esac
  printf '%s' "$_X" | grep -Eq '<Keybox|<AndroidAttestation|<AndroidKeybox' || return 1
  printf '%s' "$_X"
}

kb_value_is_xml() {
  case "$1" in
    \<*) printf '%s' "$1" | grep -Eq '<Keybox|<AndroidAttestation|<AndroidKeybox' ;;
    *) printf '%s' "$1" | base64 -d 2>/dev/null | head -c 8192 \
         | grep -Eq '<Keybox|<AndroidAttestation|<AndroidKeybox' ;;
  esac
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
  if ! printf '%s\n' "$(date +%s 2>/dev/null)" > "$KBSTATE" 2>/dev/null; then
    # Roll the Secure key and the handoff state back so a retry starts clean.
    if [ -f "$KBUNSET" ]; then
      settings delete secure "$KBKEY" 2>/dev/null || :
    else
      _OLD=$(cat "$KBSEC" 2>/dev/null)
      [ -n "$_OLD" ] && settings put secure "$KBKEY" "$_OLD" 2>/dev/null || :
    fi
    kb_config_back 2>/dev/null || :
    rm -f "$KBSTATE" "$KBFILE" "$KBSRC" "$KBKEYFILE" "$KBFMTFILE" \
          "$KBSEC" "$KBUNSET" "$KBTARGET" "$KBTARGETUNSET" \
          "$KBPATCH" "$KBPATCHUNSET" "$KBPIF" "$KBPIFUNSET" \
          "$KBPIFIMPORTED" "$KBPIFPATH" 2>/dev/null
    say "ERROR: Keybox-Status konnte nicht gespeichert werden."
    return 1
  fi
  if ! kb_apply_ts_config; then
    # Roll the Secure key and the handoff state back so a retry starts clean.
    if [ -f "$KBUNSET" ]; then
      settings delete secure "$KBKEY" 2>/dev/null || :
    else
      _OLD=$(cat "$KBSEC" 2>/dev/null)
      [ -n "$_OLD" ] && settings put secure "$KBKEY" "$_OLD" 2>/dev/null || :
    fi
    kb_config_back 2>/dev/null || :
    rm -f "$KBSTATE" "$KBFILE" "$KBSRC" "$KBKEYFILE" "$KBFMTFILE" \
          "$KBSEC" "$KBUNSET" "$KBTARGET" "$KBTARGETUNSET" \
          "$KBPATCH" "$KBPATCHUNSET" "$KBPIF" "$KBPIFUNSET" \
          "$KBPIFIMPORTED" "$KBPIFPATH" 2>/dev/null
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

lineageos_detected() {
  # A crDroid fork also carries ro.lineage.* properties. Only report real
  # LineageOS so the updater panel appears solely when LineageOS is active.
  crdroid_detected && return 1
  for _P in ro.lineage.version ro.lineage.device ro.lineage.build.version org.lineageos.version; do
    _V=$(getprop "$_P" 2>/dev/null)
    [ -n "$_V" ] && [ "$_V" != null ] && return 0
  done
  return 1
}

keybox_valid() {
  _F=$1
  [ -n "$_F" ] && [ -s "$_F" ] || return 1
  grep -q -e '<Keybox' -e '<AndroidAttestation' -e '<AndroidKeybox' "$_F" 2>/dev/null || return 1
  grep -q -e '</Keybox>' -e '</AndroidAttestation>' -e '</AndroidKeybox>' "$_F" 2>/dev/null || return 1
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
  grep -qE 'FINGERPRINT[=:]' "$_F" 2>/dev/null
}

pif_value_valid() {
  [ -n "$1" ] && [ "$1" != null ] || return 1
  printf '%s\n' "$1" | grep -qE 'FINGERPRINT[=:]' 2>/dev/null
}

dump_on_image() {
  B=$(bootdev) || return 1
  boot_is_patched "$B" || return 1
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
      printf '%s' "$_MARK" > "$PAYLOAD_MARK" 2>/dev/null || return 1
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

# Remove the extracted payload cache after a successful dump or ROM flash, so
# the working folder does not keep a ~1.6 GB payload-dump.bin around. The
# source marker is removed too, so a later dump re-extracts instead of using a
# deleted cache file.
payload_cache_clear() {
  rm -f "$PAYLOAD_CACHE" "$PAYLOAD_CACHE.tmp" "$PAYLOAD_MARK" 2>/dev/null
  return 0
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
  [ -f "${OTA_CANCEL_MARK:-$ROOT/.ota-cancelled}" ] && exit 0
  ota_status failed 0 0 "${3:-0}" "${2:-none}" "$1"
}

ota_safe() {
  printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g'
}

# Probe one mirror URL. Prints "yes" when the server answers 200/206 and the
# effective final URL confirms this mirror (or the size matches exactly).
# Everything is verified against the catalog size and SHA-256 on download
# anyway, so an occasional false positive cannot corrupt the file.
ota_mirror_probe() {
  _H="$ROOT/.mirror-hdr.$$.$2"
  _OUT=$(curl -LsS --range 0-1023 --connect-timeout 6 --max-time 15 "$1" \
    -D "$_H" -o /dev/null -w '%{http_code}|%{url_effective}' 2>/dev/null)
  _CODE=$(printf '%s' "$_OUT" | cut -d'|' -f1)
  _EFF=$(printf '%s' "$_OUT" | cut -d'|' -f2-)
  _CL=$(sed -n 's/.*[Cc]ontent-[Ll]ength: \([0-9][0-9]*\).*/\1/p' "$_H" 2>/dev/null | tail -1)
  _CR=$(sed -n 's/.*[Cc]ontent-[Rr]ange: bytes 0-1023\/\([0-9][0-9]*\).*/\1/p' "$_H" 2>/dev/null | tail -1)
  rm -f "$_H" 2>/dev/null
  case "$_CODE" in
    200|206)
      [ "$_CR" = "$3" ] && { printf 'yes'; return 0; }
      [ "$_CL" = "$3" ] && { printf 'yes'; return 0; }
      case "$_EFF" in *"$2"*) printf 'yes' ;; *) printf 'no' ;; esac
      ;;
    *) printf 'no' ;;
  esac
}

# List SourceForge mirror servers for one download URL. Prints one
# "label|url" line per mirror that currently serves the exact file (probed
# with a HEAD request against the catalog size). Prints nothing when the URL
# is not a SourceForge link. Used by ota and gapps providers.
# SourceForge's mirror_choices page is now a JS-rendered app, so the radio
# inputs are often absent; a fallback probes the well-known mirror servers
# directly, which keeps the selection working.
sf_mirror_list() {
  _U=$1
  _Z=${2:-0}
  _PROJ=$(printf '%s' "$_U" | sed -n 's#https://sourceforge.net/projects/\([^/]*\)/.*#\1#p')
  _PATH=$(printf '%s' "$_U" | sed -n 's#https://sourceforge.net/projects/[^/]*/files/\(.*\)/download#\1#p')
  [ -n "$_PROJ" ] && [ -n "$_PATH" ] || return 0
  _HTML=$(curl -fLsS --connect-timeout 10 --max-time 25 \
    "https://sourceforge.net/settings/mirror_choices?projectname=$_PROJ&filename=$_PATH" 2>/dev/null)
  : > "$ROOT/.mirror-ids.$$" 2>/dev/null
  if [ -n "$_HTML" ]; then
    printf '%s\n' "$_HTML" | awk '
      /<input type="radio" name="mirror"/ {
        if (match($0, /value="[^"]*"/)) {
          v = substr($0, RSTART+7, RLENGTH-8)
          split(v, a, ",")
          id = a[1]
          name = a[2]
          loc = ""
          getline
          if (match($0, /\([^)]*\)/)) loc = substr($0, RSTART+1, RLENGTH-2)
          if (id != "autoselect" && id != "") printf "%s|%s|%s\n", id, name, loc
        }
      }' >> "$ROOT/.mirror-ids.$$" 2>/dev/null
  fi
  if [ ! -s "$ROOT/.mirror-ids.$$" ]; then
    printf '%s\n' \
      'master|Master|' \
      'cytranet|Cytranet|' \
      'jaist|JAIST|' \
      'gigenet|GigeNET|' \
      'managedway|ManagedWay|' \
      'superb-dca2|Superb Internet|' \
      'switch|Switch|' \
      'netcologne|NetCologne|' \
      'freefr|Free France|' \
      'phoenixnap|PhoenixNAP|' \
      'umich|University of Michigan|' \
      'wayback|Wayback Machine|' \
      'osuosl|OSUOSL|' \
      'astral|Astral|' \
      'kent|Kent|' \
      'nchc|NCHC|' \
      'riborne|Riborne|' \
      'lunchbox|Lunchbox|' \
      'gmod|GMOD|' \
      'fuzh|Fuzhou University|' > "$ROOT/.mirror-ids.$$" 2>/dev/null
  fi
  _IDX=0
  _WAVE=0
  while IFS='|' read -r M NAME LOC; do
    _IDX=$((_IDX + 1))
    (
      _GO=$(ota_mirror_probe "https://sourceforge.net/projects/$_PROJ/files/$_PATH/download?use_mirror=$M" "$M" "$_Z")
      [ "$_GO" = yes ] || exit 0
      [ -n "$LOC" ] && NAME="$NAME ($LOC)"
      printf '%s|https://sourceforge.net/projects/%s/files/%s/download?use_mirror=%s\n' "$NAME" "$_PROJ" "$_PATH" "$M"
    ) > "$ROOT/.mirror-out.$$.$_IDX" 2>/dev/null &
    _WAVE=$((_WAVE + 1))
    # Probe in small waves so SourceForge does not throttle the burst.
    if [ "$_WAVE" -eq 4 ]; then wait; _WAVE=0; fi
  done < "$ROOT/.mirror-ids.$$"
  [ "$_WAVE" -ne 0 ] && wait
  rm -f "$ROOT/.mirror-ids.$$" 2>/dev/null
  _I=1
  while [ "$_I" -le "$_IDX" ]; do
    if [ -s "$ROOT/.mirror-out.$$.$_I" ]; then cat "$ROOT/.mirror-out.$$.$_I" 2>/dev/null; fi
    rm -f "$ROOT/.mirror-out.$$.$_I" 2>/dev/null
    _I=$((_I + 1))
  done
}

# Build the selectable mirror list for one catalog download URL. Prints one
# "label|url" line per mirror, "Official" first. Only mirrors that currently
# serve the exact file are kept (probed with a HEAD request against the
# catalog size). The file is later verified against the official size and
# SHA-256 anyway, so a wrong mirror fails.
ota_mirror_list() {
  _P=$1
  _U=$2
  _Z=${3:-0}
  mkdir -p "$ROOT" 2>/dev/null
  case "$_P" in
    ota)
      printf 'Official|%s\n' "$_U"
      case "$_U" in *sourceforge.net*)
        sf_mirror_list "$_U" "$_Z"
        ;;
      esac
      ;;
    los)
      printf 'Official|%s\n' "$_U"
      curl -fLsS --connect-timeout 10 --max-time 25 "$_U?mirrorlist" 2>/dev/null \
        | grep -oE 'href="https://[^"]+\.zip"' \
        | sed -n 's/^href="\(https:\/\/[^"]*\.zip\)"/\1/p' \
        | sort -u > "$ROOT/.mirror-ids.$$" 2>/dev/null
      _IDX=0
      _WAVE=0
      while read -r _MURL; do
        _IDX=$((_IDX + 1))
        (
          _MH=$(printf '%s' "$_MURL" | sed 's#https://\([^/]*\)/.*#\1#')
          _GO=$(ota_mirror_probe "$_MURL" "$_MH" "$_Z")
          [ "$_GO" = yes ] || exit 0
          printf '%s|%s\n' "$_MH" "$_MURL"
        ) > "$ROOT/.mirror-out.$$.$_IDX" 2>/dev/null &
        _WAVE=$((_WAVE + 1))
        # Probe in small waves so mirror hosts do not throttle the burst.
        if [ "$_WAVE" -eq 4 ]; then wait; _WAVE=0; fi
      done < "$ROOT/.mirror-ids.$$"
      [ "$_WAVE" -ne 0 ] && wait
      rm -f "$ROOT/.mirror-ids.$$" 2>/dev/null
      _I=1
      while [ "$_I" -le "$_IDX" ]; do
        if [ -s "$ROOT/.mirror-out.$$.$_I" ]; then cat "$ROOT/.mirror-out.$$.$_I" 2>/dev/null; fi
        rm -f "$ROOT/.mirror-out.$$.$_I" 2>/dev/null
        _I=$((_I + 1))
      done
      ;;
    gapps)
      printf 'Official|%s\n' "$_U"
      case "$_U" in *sourceforge.net*)
        sf_mirror_list "$_U" "$_Z"
        ;;
      esac
      ;;
  esac
}

# Select the mirror URL for an index (0 = official) from the cached mirror
# list only, so the download starts immediately after confirmation. When no
# fresh cache exists, only index 0 (official) is available; the UI probe
# already filled the cache at selection time.
ota_mirror_pick_cached() {
  _U=$1
  _IDX=$2
  _CACHE="$ROOT/.mirrors-$(printf '%s' "$_U" | sha256sum 2>/dev/null | cut -c1-16)"
  _AGE=9999
  if [ -f "$_CACHE" ]; then
    _MT=$(stat -c %Y "$_CACHE" 2>/dev/null)
    case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
    _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
    _AGE=$((_NOW - _MT))
  fi
  if [ -f "$_CACHE" ] && [ "$_AGE" -ge 0 ] && [ "$_AGE" -le 300 ]; then
    _N=0
    while IFS='|' read -r _L _UR; do
      if [ "$_N" -eq "$_IDX" ]; then printf '%s' "$_UR"; return 0; fi
      _N=$((_N + 1))
    done < "$_CACHE"
    return 1
  fi
  if [ "$_IDX" -eq 0 ] 2>/dev/null; then printf '%s' "$_U"; return 0; fi
  return 1
}

# Mirror list action: rebuild the selectable mirrors for a catalog entry. Only
# caches are read; nothing is fetched from the network catalog. Probing is
# cached for 5 minutes and skipped entirely unless the last argument is 1, so
# the normal UI flow never waits for mirror probes.
# Encode a mirror list file (one `label|url` per line) as a STATUS=ok JSON record.
say_mirrors() {
  _F=$1
  _N=$2
  _J='{"count":'$_N',"list":['
  _SEP=
  while IFS='|' read -r _ML _MU; do
    [ -n "$_ML" ] || continue
    _J="$_J$_SEP{\"label\":\"$(_jsonesc "$_ML")\",\"url\":\"$(_jsonesc "$_MU")\"}"
    _SEP=,
  done < "$_F"
  _J="$_J]}"
  say_json "$_J"
}

mirrors_action() {
  _P=$1
  _E=${2:-1}
  _PROBE=0
  shift 2
  case "$_P" in
    ota)
      _DEV=${1:-}; _WANT=${2:-}
      _PROBE=${3:-0}
      case "$_E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
      [ -f "$OTA_CACHE" ] || { say_json '{"count":1,"list":[{"label":"Official","url":""}]}'; return; }
      _C=$(ota_count) || ota_fail "OTA_EMPTY"
      [ "$_E" -le "${_C:-0}" ] || ota_fail "BAD_ENTRY"
      _U=$(ota_str "$_E" download)
      _Z=$(ota_num "$_E" size)
      case "$_Z" in ''|*[!0-9]*) _Z=0 ;; esac
      [ -n "$_U" ] || ota_fail "OTA_BAD_ENTRY"
      ;;
    los)
      _DEV=${1:-}; _WANT=${2:-}
      _PROBE=${3:-0}
      case "$_E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
      [ -f "$LOS_CACHE" ] || { say_json '{"count":1,"list":[{"label":"Official","url":""}]}'; return; }
      _C=$(los_count) || ota_fail "OTA_EMPTY"
      [ "$_E" -le "${_C:-0}" ] || ota_fail "BAD_ENTRY"
      _U=$(los_str "$_E" download)
      _Z=$(los_num "$_E" size)
      case "$_Z" in ''|*[!0-9]*) _Z=0 ;; esac
      [ -n "$_U" ] || ota_fail "OTA_BAD_ENTRY"
      ;;
    gapps)
      _VENDOR=${1:-mindthegapps}
      _V=${2:-$(gapps_android)}
      _A=${3:-$(gapps_arch)}
      _REL=${4:-}
      _PROBE=${5:-0}
      [ -f "$GAPPS_VARIANTS" ] || {
        ota_fetch_busy "$GAPPS_FETCH_STATE" && ota_fail "GAPPS_FETCH_BUSY"
        lock_acquire gapps_fetch || ota_fail "GAPPS_FETCH_BUSY"
        gapps_ensure "$_VENDOR" "$_V" "$_A" "$_REL" || { lock_release gapps_fetch; ota_fail "GAPPS_FETCH_FAILED"; }
        lock_release gapps_fetch
      }
      case "$_E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
      _C=$(gapps_count) || ota_fail "GAPPS_EMPTY"
      [ "$_E" -le "${_C:-0}" ] || ota_fail "BAD_ENTRY"
      _LINE=$(sed -n "${_E}p" "$GAPPS_VARIANTS" 2>/dev/null)
      _OLDIFS=$IFS
      IFS="$(printf '\t')"
      case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
      set -- $_LINE
      [ "$_NOGLOB" = on ] || set +f
      IFS=$_OLDIFS
      _U="${7:-}"
      _Z="${6:-}"
      case "$_Z" in ''|*[!0-9]*) _Z=0 ;; esac
      [ -n "$_U" ] || ota_fail "GAPPS_BAD_ENTRY"
      ;;
    *) ota_fail "BAD_TARGET" ;;
  esac
  _CACHE="$ROOT/.mirrors-$(printf '%s' "$_U" | sha256sum 2>/dev/null | cut -c1-16)"
  _AGE=9999
  if [ -f "$_CACHE" ]; then
    _MT=$(stat -c %Y "$_CACHE" 2>/dev/null)
    case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
    _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
    _AGE=$((_NOW - _MT))
  fi
  if [ "$_PROBE" != 1 ] && [ -f "$_CACHE" ] && [ "$_AGE" -ge 0 ] && [ "$_AGE" -le 300 ]; then
    _N=$(wc -l < "$_CACHE" 2>/dev/null); case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
    say_mirrors "$_CACHE" "$_N"
    return
  fi
  if [ "$_PROBE" != 1 ]; then
    printf 'Official|%s\n' "$_U" > "$ROOT/.mirrors.tmp.$$" 2>/dev/null
    _F="$ROOT/.mirrors.tmp.$$"
  else
    ota_mirror_list "$_P" "$_U" "$_Z" > "$ROOT/.mirrors.tmp.$$" 2>/dev/null
    mv -f "$ROOT/.mirrors.tmp.$$" "$_CACHE" 2>/dev/null
    _F="$_CACHE"
  fi
  _N=$(wc -l < "$_F" 2>/dev/null); case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
  say_mirrors "$_F" "$_N"
  [ "$_F" = "$ROOT/.mirrors.tmp.$$" ] && rm -f "$_F" 2>/dev/null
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
  G=$(hash_file "$P")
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
  _C="$ROOT/.ota-sf-listing-$DEV-$DIRSF-$BR"
  if [ -f "$_C" ] && [ -s "$_C" ]; then
    _MT=$(stat -c '%Y' "$_C" 2>/dev/null)
    case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
    _NOW=$(date '+%s' 2>/dev/null)
    case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
    if [ "$_MT" -gt 0 ] && [ "$_NOW" -gt 0 ] && [ $((_NOW - _MT)) -ge 0 ] && [ $((_NOW - _MT)) -lt 1800 ]; then
      cat "$_C"
      return 0
    fi
  fi
  _HTML=$(curl -fLsS --connect-timeout 10 --max-time 40 "$URL" 2>/dev/null) || { [ -s "$_C" ] && cat "$_C" && return 0; return 0; }
  if [ -n "$_HTML" ]; then
    printf '%s' "$_HTML" > "$_C.tmp" 2>/dev/null && mv -f "$_C.tmp" "$_C" 2>/dev/null
  elif [ -s "$_C" ]; then
    cat "$_C"
    return 0
  fi
  printf '%s' "$_HTML"
}

fetch_progress() {
  # $1 = state file, $2 = percent, $3 = detail (no spaces)
  printf 'STATE=running PCT=%s DETAIL=%s PID=%s\n' "$2" "$3" "$$" \
    > "$1.tmp" 2>/dev/null
  mv -f "$1.tmp" "$1" 2>/dev/null
}

ota_fetch_progress() {
  fetch_progress "$OTA_FETCH_STATE" "$1" "$2"
}

ota_fetch() {
  DEV="$1"
  WANT="${2:-}"
  [ -n "$DEV" ] || DEV=$(ota_device) || return 1
  DEV=$(ota_safe "$(printf '%s' "$DEV" | tr 'A-Z' 'a-z')")
  [ -n "$DEV" ] || return 1
  mkdir -p "$ROOT" || return 1
  # Clean up orphaned temp files left by interrupted runs of previous PIDs.
  for _w in "$ROOT/.ota-sf".* "$ROOT/.ota-ent".*; do
    [ -e "$_w" ] && rm -f "$_w" 2>/dev/null
  done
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
  rm -f "$OTA_CACHE.tmp" 2>/dev/null
  for _w in "$OTA_BRANCH_TMP".*; do [ -e "$_w" ] && rm -f "$_w" 2>/dev/null; done
  printf '{\n  "response": [\n' > "$OTA_CACHE.tmp" || return 1
  FIRST=1
  FOUND=0
  _BRN=0
  _BRT=0
  for BR in $BRS; do _BRT=$((_BRT+1)); done
  _BRN=0
  ota_fetch_progress 0 "branches-0/$_BRT"
  for BR in $BRS; do
    _BRN=$((_BRN+1))
    _PCT=$((10 + 60 * _BRN / _BRT))
    ota_fetch_progress "$_PCT" "branches-$_BRN/$_BRT"
    URL="https://raw.githubusercontent.com/crdroidandroid/android_vendor_crDroidOTA/$BR/$DEV.json"
    ( curl -fLsS --connect-timeout 10 --max-time 40 -o "$OTA_BRANCH_TMP.$_BRN" "$URL" 2>/dev/null || exit 0
      [ -s "$OTA_BRANCH_TMP.$_BRN" ] || exit 0
      grep -q '"response"' "$OTA_BRANCH_TMP.$_BRN" || exit 0
      awk '
        /"response"[[:space:]]*:/ { inside=1; next }
        inside && /^[[:space:]]*\]/ { exit }
        inside { print }
      ' "$OTA_BRANCH_TMP.$_BRN" > "$ROOT/.ota-ent.$_BRN" 2>/dev/null
    ) &
  done
  wait
  _BRN=0
  for BR in $BRS; do
    _BRN=$((_BRN+1))
    ENTRIES=$(cat "$ROOT/.ota-ent.$_BRN" 2>/dev/null)
    [ -n "$ENTRIES" ] || continue
    if [ "$FIRST" -eq 0 ]; then printf ',\n' >> "$OTA_CACHE.tmp"; fi
    # Official crDroidOTA API entries use "url" for the download link, while
    # the SourceForge entries written below use "download". Normalize the
    # official entries to "download" so the cache, ota_str/ota_num, the
    # ST list and the WebUI filter all agree on one field name.
    printf '%s\n' "$ENTRIES" | sed '/^[[:space:]]*"url"[[:space:]]*:[[:space:]]*"/s/"url"/"download"/' >> "$OTA_CACHE.tmp"
    FIRST=0
    FOUND=$((FOUND + 1))
  done
  for _w in "$OTA_BRANCH_TMP".* "$ROOT/.ota-ent".*; do [ -e "$_w" ] && rm -f "$_w" 2>/dev/null; done
  [ "$FOUND" -gt 0 ] || { rm -f "$OTA_CACHE.tmp"; return 1; }
  # --- add SourceForge-only builds not announced in the official JSON -------
  _SFN=0
  _SZN=0
  ota_fetch_progress 72 "sourceforge-0/$_BRT"
  _F="$ROOT/.ota-sf.$$"
  rm -f "$_F" "$_F.rows" "$_F.sz."* 2>/dev/null
  for BR in $BRS; do
    _SFN=$((_SFN+1))
    _PCT=$((72 + 13 * _SFN / _BRT))
    ota_fetch_progress "$_PCT" "sourceforge-$_SFN/$_BRT"
    ( HTML=$(ota_sf_entries "$DEV" "$BR") || exit 0
      [ -n "$HTML" ] || exit 0
      SF_DIR=$(ota_sf_branch_dir "$BR") || exit 0
      printf '%s' "$HTML" | awk -v dir="$SF_DIR" '
        function clean(s) { gsub(/\\"/, "\"", s); return s }
        {
          line = $0
          while (match(line, /"name":"crDroidAndroid-[^"]+\.zip"/)) {
            t = substr(line, RSTART+8, RLENGTH-9); t = clean(t)
            rest = substr(line, RSTART+RLENGTH)
            if (match(rest, /"sha256":"[a-f0-9]{64}"/)) {
              h = substr(rest, RSTART+10, RLENGTH-11)
              sz = 0
              if (match(rest, /"size":[0-9]+/)) {
                sz = substr(rest, RSTART+7, RLENGTH-7)
              }
              printf "%s|%s|%s|%s\n", t, h, sz, dir
            }
            line = rest
          }
        }
      ' > "$_F.$_SFN" 2>/dev/null
    ) &
  done
  wait
  _SFN=0
  for BR in $BRS; do
    _SFN=$((_SFN+1))
    cat "$_F.$_SFN" 2>/dev/null >> "$_F"
  done
  rm -f "$_F".[0-9]* 2>/dev/null
  if [ -s "$_F" ]; then
    : > "$_F.rows"
    : > "$_F.probe"
    _NUM=0
    while IFS='|' read -r SF_NAME SF_HASH SF_SIZE SF_DIR; do
      [ -n "$SF_NAME" ] && [ -n "$SF_HASH" ] || continue
      grep -q "\"$SF_NAME\"" "$OTA_CACHE.tmp" && continue
      _NUM=$((_NUM+1))
      SF_URL="https://sourceforge.net/projects/crdroid/files/$DEV/$SF_DIR/$SF_NAME/download"
      case "$SF_SIZE" in ''|*[!0-9]*) SF_SIZE=0 ;; esac
      printf '%s|%s|%s|%s\n' "$SF_NAME" "$SF_HASH" "$SF_URL" "$SF_SIZE" >> "$_F.rows"
      if [ "$SF_SIZE" -gt 0 ] 2>/dev/null; then
        # Size is already in the SourceForge page JSON: no HEAD probe needed.
        printf '%s' "$SF_SIZE" > "$_F.sz.$_NUM"
      else
        printf '%s|%s\n' "$_NUM" "$SF_URL" >> "$_F.probe"
      fi
    done < "$_F"
    _TOT=$(wc -l < "$_F.rows" 2>/dev/null); case "$_TOT" in ''|*[!0-9]*) _TOT=0 ;; esac
    # Parallel HEAD size probes in waves of 4, only for rows without a size.
    _RN=0
    while IFS='|' read -r _RN PF_URL; do
      ( SZ=$(ota_sf_size "$PF_URL"); case "$SZ" in ''|*[!0-9]*) SZ=0 ;; esac
        printf '%s' "$SZ" > "$_F.sz.$_RN" ) &
      if [ $((_RN % 4)) -eq 0 ]; then wait; fi
    done < "$_F.probe"
    wait
    _RN=0
    while IFS='|' read -r SF_NAME SF_HASH SF_URL SF_SIZE; do
      _RN=$((_RN+1))
      SZ=$(cat "$_F.sz.$_RN" 2>/dev/null)
      case "$SZ" in ''|0) continue ;; esac
      VER=$(printf '%s' "$SF_NAME" | sed -n 's/.*-v\([0-9][0-9.]*\).zip/\1/p')
      printf ',\n' >> "$OTA_CACHE.tmp"
      _SZN=$((_SZN + 1))
      _PCT=$((86 + 12 * _SZN / _TOT))
      [ "$_PCT" -gt 100 ] && _PCT=100
      ota_fetch_progress "$_PCT" "sizes-$_SZN"
      printf '    {\n      "maintainer": "SourceForge",\n      "filename": "%s",\n      "download": "%s",\n      "sha256": "%s",\n      "size": %s,\n      "version": "%s",\n      "buildtype": "SourceForge"\n    }\n' \
        "$SF_NAME" "$SF_URL" "$SF_HASH" "$SZ" "$VER" >> "$OTA_CACHE.tmp"
      FOUND=$((FOUND + 1))
    done < "$_F.rows"
  fi
  rm -f "$_F" "$_F.rows" "$_F.probe" "$_F.sz."* 2>/dev/null
  printf '  ]\n}\n' >> "$OTA_CACHE.tmp" || return 1
  mv -f "$OTA_CACHE.tmp" "$OTA_CACHE" || return 1
  printf '%s' "$WANT" > "$OTA_BRANCH_SEL" 2>/dev/null
  printf '%s' "$DEV" > "$OTA_SELECTED" 2>/dev/null
  # Synchronous in-action fetches (list/download/verify) must publish the
  # final state; otherwise a stale "running" record with a dead PID makes the
  # WebUI report a failure ~20 s later even though the fetch succeeded.
  printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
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
  # Like ota_state_out: never report a stale "running" state forever. A live
  # worker PID is trusted; a running record whose worker died more than 20s
  # ago becomes STALE so the WebUI poller stops.
  ST="$1"
  [ -f "$ST" ] || { printf 'STATE=idle DETAIL=idle\n'; return 0; }
  if grep -q '^STATE=running' "$ST" 2>/dev/null; then
    if ota_fetch_busy "$ST"; then
      cat "$ST"
    else
      _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
      _MT=$(stat -c %Y "$ST" 2>/dev/null); case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
      if [ $((_NOW - _MT)) -lt 20 ]; then
        cat "$ST"
      else
        printf 'STATE=failed DETAIL=STALE\n'
      fi
    fi
    return 0
  fi
  cat "$ST"
}

ota_fetch_worker() {
  DEV="$1"
  WANT="$2"
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
  if ota_fetch "$DEV" "$WANT"; then
    printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
  else
    printf 'STATE=failed PCT=0 DETAIL=OTA_FETCH_FAILED PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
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

# Print a persisted download state, but never keep reporting "running" for a
# worker that crashed, was killed, or disappeared across a reboot. Otherwise
# the WebUI polls forever. A state file that was updated within the last 20s,
# or whose worker process is still alive, is trusted as running; a stale
# "running" record becomes INTERRUPTED so the poller stops.
ota_state_out() {
  _STF=$1
  if [ ! -f "$_STF" ]; then
    printf 'STATE=idle PCT=0 GOT=0 TOTAL=0 NAME=none DETAIL=idle\n'
    return 0
  fi
  if grep -q '^STATE=running' "$_STF" 2>/dev/null; then
    # Fast path: a live worker PID is authoritative. Only when the worker is
    # gone do we pay for date/stat to distinguish a just-finished run from a
    # crashed one.
    if "$2"; then
      cat "$_STF"
    else
      _NOW=$(date +%s 2>/dev/null)
      _MT=$(stat -c %Y "$_STF" 2>/dev/null)
      if [ -n "$_NOW" ] && [ -n "$_MT" ] && [ $((_NOW - _MT)) -lt 20 ]; then
        cat "$_STF"
      else
        printf 'STATE=failed PCT=0 GOT=0 TOTAL=0 NAME=none DETAIL=INTERRUPTED\n'
      fi
    fi
    return 0
  fi
  cat "$_STF"
}

ota_status() {
  [ -n "$DIR" ] || return 1
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=%s PCT=%s GOT=%s TOTAL=%s NAME=%s DETAIL=%s\n' \
    "$1" "${2:-0}" "${3:-0}" "${4:-0}" "$(ota_safe "${5:-none}")" \
    "$(ota_safe "${6:-idle}")" > "$OTA_STATE.tmp" 2>/dev/null || return 1
  mv -f "$OTA_STATE.tmp" "$OTA_STATE" 2>/dev/null
}

# --- crDroid system updater (A/B OTA apply, never reboots) ------------------
# The crDroid updater applies an OTA ZIP to the inactive slot through
# update_engine. We reuse the same path instead of extracting the payload: read
# the payload offsets from META-INF/com/android/metadata, pass the properties
# from payload_properties.txt as headers, and follow the update_engine status.
SU_STATE="$ROOT/sysupd-status"
SU_LOG="$ROOT/sysupd.log"
SU_DONE="$ROOT/sysupd-done"
SU_WORK="$ROOT/sysupd-work"
# update_engine cannot read /sdcard (fuse). Packages selected there are staged
# into /data/ota_package, which carries the ota_package_file label.
SU_STAGE=/data/ota_package/rdes-sysupd.zip

# The LineageOS updater is the same engine with its own state, so both
# sections can run independently and never confuse their status or done
# marker. The shared functions read these globals, so a losupd action sets
# them before calling the common implementation.
LU_STATE="$ROOT/losupd-status"
LU_LOG="$ROOT/losupd.log"
LU_DONE="$ROOT/losupd-done"
LU_WORK="$ROOT/losupd-work"
LU_STAGE=/data/ota_package/rdes-losupd.zip

losupd_setvars() {
  SU_STATE=$LU_STATE
  SU_LOG=$LU_LOG
  SU_DONE=$LU_DONE
  SU_WORK=$LU_WORK
  SU_STAGE=$LU_STAGE
  SU_MODE=lineage
  SU_WORKER=losupd-worker
  SU_LOG_LABEL=los
}

# LineageOS OTA ZIPs: the official updater folder plus Downloads, newest first,
# each physical file once. crDroid ZIPs are excluded by name.
losupd_sources() {
  _SEEN=' '
  {
    ls -t /data/lineageos_updates/*.zip 2>/dev/null
    ls -t /sdcard/Download/*[Ll][Ii][Nn][Ee][Aa][Gg][Ee]*.zip 2>/dev/null
    ls -t "$DIR"/*[Ll][Ii][Nn][Ee][Aa][Gg][Ee]*.zip 2>/dev/null
    ls -t "$MDIR"/*[Ll][Ii][Nn][Ee][Aa][Gg][Ee]*.zip 2>/dev/null
  } | while IFS= read -r _F; do
    [ -f "$_F" ] || continue
    case "$_F" in *' '*) continue ;; esac
    _FL=$(printf '%s' "$_F" | tr 'A-Z' 'a-z')
    case "$_FL" in *crdroid*) continue ;; esac
    _ID=$(stat -c '%d:%i' "$_F" 2>/dev/null) || _ID=$_F
    case " $_SEEN " in *" $_ID "*) continue ;; esac
    _SEEN="$_SEEN $_ID"
    printf '%s|' "$_F"
  done
}

# Shared post-flash recovery write. Uses the active global state (SU_DONE,
# SU_WORK, ...), so both the crDroid and the LineageOS sections run the exact
# same, verified write.
sysupd_recovery_run() {
  # All partition writers share one lock so two flashes cannot interleave
  # writes into the same recovery/boot partition.
  lock_acquire recovery_flash || payload_fail "BUSY"
  trap 'lock_release recovery_flash' EXIT
  S=$(sysupd_done_slot) || payload_fail "SYSUPD_NOT_FLASHED"
  _AV=$(slot); _AV=${_AV#_}
  case "$_AV" in a|b) ;; *) _AV= ;; esac
  if [ -n "$_AV" ] && [ "$_AV" = "$S" ]; then
    sysupd_log "recovery refused: target slot $S is the active slot"
    payload_fail "SYSUPD_WRONG_SLOT"
  fi
  B=/dev/block/by-name/recovery_$S
  [ -e "$B" ] || payload_fail "RECOVERY_DEVICE_MISSING"
  SRC=${1:-}
  if [ -n "$SRC" ]; then
    recovery_src_ok "$SRC" || payload_fail "RECOVERY_BAD_TARGET"
    # A slot-named backup must match the slot that received the OTA.
    case "${SRC##*/}" in
      recovery_a.img) [ "$S" = a ] || payload_fail "RECOVERY_WRONG_SLOT" ;;
      recovery_b.img) [ "$S" = b ] || payload_fail "RECOVERY_WRONG_SLOT" ;;
    esac
  else
    for _BASE in "$DIR" "$MDIR"; do
      if [ -f "$_BASE/recovery_$S.img" ]; then
        SRC=$_BASE/recovery_$S.img
        break
      fi
    done
  fi
  [ -n "$SRC" ] || payload_fail "SYSUPD_RECOVERY_MISSING"
  magic_ok "$SRC" || payload_fail "RECOVERY_INVALID"
  _VA=$(slot)
  sysupd_log "recovery start slot=$S active=${_VA#_} src=$SRC dev=$B"
  backup_recoveries
  if blk_setrw "$B"; then
    sysupd_log "recovery setrw ok dev=$B"
  else
    sysupd_log "recovery setrw fail dev=$B"
  fi
  mkdir -p "$SU_WORK" 2>/dev/null || :
  _DDERR=$SU_WORK/dd-err.$$
  if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
    # A transient device busy right after the OTA is possible; retry once
    # before giving up.
    sleep 2
    if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
      sysupd_log "recovery FAIL dd slot=$S src=$SRC dev=$B err=$(tr '\n' ' ' < "$_DDERR" 2>/dev/null | head -c 200)"
      rm -f "$_DDERR" 2>/dev/null
      payload_fail "RECOVERY_DD_FAILED"
    fi
  fi
  rm -f "$_DDERR" 2>/dev/null
  sync
  if ! _VR=$(verify_write "$SRC" "$B"); then
    sysupd_log "recovery FAIL verify slot=$S src=$SRC dev=$B"
    payload_fail "RECOVERY_VERIFY"
  fi
  sysupd_log "recovery OK slot=$S src=$SRC dev=$B sha=$_VR"
  say "OK_SYSUPD_RECOVERY:$S:$SRC"
}

# Shared post-flash boot write, same pattern as the recovery write.
sysupd_boot_run() {
  # All partition writers share one lock (see sysupd_recovery_run).
  lock_acquire recovery_flash || payload_fail "BUSY"
  trap 'lock_release recovery_flash' EXIT
  root_kind >/dev/null || payload_fail "SYSUPD_NO_APATCH"
  S=$(sysupd_done_slot) || payload_fail "SYSUPD_NOT_FLASHED"
  _AV=$(slot); _AV=${_AV#_}
  case "$_AV" in a|b) ;; *) _AV= ;; esac
  if [ -n "$_AV" ] && [ "$_AV" = "$S" ]; then
    sysupd_log "boot refused: target slot $S is the active slot"
    payload_fail "SYSUPD_WRONG_SLOT"
  fi
  _BDEV=/dev/block/by-name/boot_$S
  [ -e "$_BDEV" ] || payload_fail "SYSUPD_BOOT_DEV_MISSING"
  IMG=${1:-}
  if [ -n "$IMG" ]; then
    case "$IMG" in
      *..*|*'|'*|*';'*|*'&'*|*"'"*) payload_fail "SYSUPD_BAD_TARGET" ;;
      "$DIR"/*|"$MDIR"/*|"$ROOT/images/"*|"$SU_WORK/"*) ;;
      *) payload_fail "SYSUPD_BAD_TARGET" ;;
    esac
    [ -f "$IMG" ] || payload_fail "SYSUPD_NO_BOOT"
  else
    # The already patched boot image from the working folder is used first.
    # That is the image the user prepared for APatch, KernelSU or Magisk.
    # The live boot image of the running slot is only the fallback.
    IMG=$(on_image) || IMG=
    if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
      IMG=$(sysupd_carry_boot) || IMG=
    fi
  fi
  [ -n "$IMG" ] && [ -f "$IMG" ] || payload_fail "SYSUPD_NO_BOOT"
  magic_ok "$IMG" || payload_fail "SYSUPD_BOOT_INVALID"
  _VA=$(slot)
  sysupd_log "boot start slot=$S active=${_VA#_} src=$IMG dev=$_BDEV"
  if blk_setrw "$_BDEV"; then
    sysupd_log "boot setrw ok dev=$_BDEV"
  else
    sysupd_log "boot setrw fail dev=$_BDEV"
  fi
  mkdir -p "$SU_WORK" 2>/dev/null || :
  _DDERR=$SU_WORK/dd-err.$$
  sysdiff_capture >/dev/null 2>&1 || :
  if ! dd if="$IMG" of="$_BDEV" bs=4M 2>"$_DDERR"; then
    sleep 2
    if ! dd if="$IMG" of="$_BDEV" bs=4M 2>"$_DDERR"; then
      sysupd_log "boot FAIL dd slot=$S src=$IMG dev=$_BDEV err=$(tr '\n' ' ' < "$_DDERR" 2>/dev/null | head -c 200)"
      rm -f "$_DDERR" 2>/dev/null
      payload_fail "SYSUPD_BOOT_DD_FAILED"
    fi
  fi
  rm -f "$_DDERR" 2>/dev/null
  sync
  if ! _VB=$(verify_write "$IMG" "$_BDEV"); then
    sysupd_log "boot FAIL verify slot=$S src=$IMG dev=$_BDEV"
    payload_fail "SYSUPD_BOOT_VERIFY"
  fi
  sysupd_log "boot OK slot=$S src=$IMG dev=$_BDEV sha=$_VB"
  rm -f "$ROOT/.boot-state-cache" 2>/dev/null
  say "OK_SYSUPD_BOOT:$S:$IMG"
}

apatch_detected() {
  [ -e /data/adb/apd ] && return 0
  [ -e /data/adb/ap/bin/kptools ] && return 0
  [ -d /data/adb/ap ] && return 0
  return 1
}

# Which root system patched the boot image of the running slot. APatch,
# KernelSU and Magisk all patch the boot partition in place, so the patched
# image can be carried over to the slot that received the OTA.
root_kind() {
  if apatch_detected; then printf 'apatch'; return 0; fi
  if [ -d /data/adb/ksu ] || [ -e /data/adb/ksu/bin/ksud ]; then
    printf 'kernelsu'; return 0
  fi
  if [ -d /data/adb/magisk ] || [ -e /data/adb/magisk/magiskinit ] ||
     [ -x /sbin/magisk ] || [ -x /debug_ramdisk/magisk ]; then
    printf 'magisk'; return 0
  fi
  if command -v magisk >/dev/null 2>&1; then printf 'magisk'; return 0; fi
  return 1
}

# Copy the boot image of the running slot. The live partition already carries
# the root patch of APatch, KernelSU or Magisk, so it is a safe fallback when
# the working folder holds no patched boot image.
sysupd_carry_boot() {
  _A=$(slot); _A=${_A#_}
  case "$_A" in a|b) ;; *) return 1 ;; esac
  _SRC=/dev/block/by-name/boot_$_A
  [ -e "$_SRC" ] || return 1
  mkdir -p "$SU_WORK" 2>/dev/null || return 1
  _DST=$SU_WORK/boot-carry.img
  rm -f "$_DST" 2>/dev/null
  dd if="$_SRC" of="$_DST" bs=4M 2>/dev/null || {
    rm -f "$_DST" 2>/dev/null
    return 1
  }
  sync
  printf '%s' "$_DST"
}

inactive_slot() {
  _S=$(slot)
  _S=${_S#_}
  case "$_S" in
    a) printf 'b' ;;
    b) printf 'a' ;;
    *) return 1 ;;
  esac
}

# SPL of the installed ROM. The runtime property can be raised by an integrity
# module, so the value is read from the build.prop of the running ROM instead
# of the spoofable runtime property.
installed_spl() {
  _S=
  for _F in /system/build.prop /system/etc/build.prop; do
    [ -f "$_F" ] || continue
    _S=$(sed -n 's/^ro\.build\.version\.security_patch=//p' "$_F" 2>/dev/null \
      | head -1 | tr -d '\r')
    [ -n "$_S" ] && break
  done
  [ -n "$_S" ] || _S=$(getprop ro.build.version.security_patch 2>/dev/null)
  printf '%s' "$_S"
}

# Post-flash target slot, or nothing once the reboot already switched to it.
sysupd_done_slot() {
  [ -f "$SU_DONE" ] || return 1
  _D=$(cat "$SU_DONE" 2>/dev/null)
  case "$_D" in a|b) ;; *) return 1 ;; esac
  _A=$(slot)
  _A=${_A#_}
  if [ "$_D" = "$_A" ]; then
    rm -f "$SU_DONE" 2>/dev/null
    return 1
  fi
  printf '%s' "$_D"
}

sysupd_busy() {
  [ -f "$SU_STATE" ] || return 1
  grep -q '^STATE=running' "$SU_STATE" 2>/dev/null || return 1
  _P=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$SU_STATE" 2>/dev/null)
  [ -n "$_P" ] && kill -0 "$_P" 2>/dev/null
}

sysupd_status() {
  # state pct detail [slot] [pid] [size]
  mkdir -p "$ROOT" 2>/dev/null || return 1
  printf 'STATE=%s PCT=%s DETAIL=%s SLOT=%s PID=%s SIZE=%s\n' \
    "$1" "${2:-0}" "$(ota_safe "${3:-idle}")" "${4:-none}" "${5:-}" "${6:-${SU_SIZE:-0}}" \
    > "$SU_STATE.tmp" 2>/dev/null || return 1
  mv -f "$SU_STATE.tmp" "$SU_STATE" 2>/dev/null
}

# Never report a crashed worker as running forever. A record touched within the
# last 20 seconds or owned by a live worker is trusted; anything else becomes
# INTERRUPTED so the WebUI can stop polling.
sysupd_state_out() {
  if [ ! -f "$SU_STATE" ]; then
    printf 'STATE=idle PCT=0 DETAIL=idle SLOT=none SIZE=0\n'
    return 0
  fi
  if grep -q '^STATE=running' "$SU_STATE" 2>/dev/null && ! sysupd_busy; then
    _NOW=$(date +%s 2>/dev/null)
    _MT=$(stat -c %Y "$SU_STATE" 2>/dev/null)
    if [ -n "$_NOW" ] && [ -n "$_MT" ] && [ $((_NOW - _MT)) -ge 20 ]; then
      printf 'STATE=failed PCT=0 DETAIL=INTERRUPTED SLOT=none SIZE=0\n'
      return 0
    fi
  fi
  cat "$SU_STATE"
}

# List candidate OTA ZIPs, newer folders first, each physical file once.
sysupd_sources() {
  {
    ls -t /data/crdroid_updates/*.zip 2>/dev/null
    ls -t /sdcard/Download/*[Cc][Rr][Dd][Rr][Oo][Ii][Dd]*.zip 2>/dev/null
    ls -t "$DIR"/*[Cc][Rr][Dd][Rr][Oo][Ii][Dd]*.zip 2>/dev/null
    ls -t "$MDIR"/*[Cc][Rr][Dd][Rr][Oo][Ii][Dd]*.zip 2>/dev/null
  } | while IFS= read -r _F; do
    [ -f "$_F" ] || continue
    case "$_F" in *' '*) continue ;; esac
    _ID=$(stat -c '%d:%i' "$_F" 2>/dev/null) || _ID=$_F
    case " $_SEEN " in *" $_ID "*) continue ;; esac
    _SEEN="$_SEEN $_ID"
    printf '%s|' "$_F"
  done
}

# Recovery images that can be written to the slot that received the OTA.
sysupd_recovery_list() {
  _S=$1
  _MODE=${2:-paths}
  case "$_S" in a|b) ;; *) _S= ;; esac
  _SEEN=' '
  # The slot backups first, then custom recovery builds from the folder. The
  # target-slot filter only applies to the named backups; a custom image is
  # always listed and can be written to either slot. The same physical file
  # is listed once even when both folder paths resolve, so the name is the
  # dedup key (dev:ino differs across the /sdcard fuse mount).
  for _N in recovery_a.img recovery_b.img; do
    if [ -n "$_S" ]; then
      case "$_N" in recovery_"$_S".img) ;; *) continue ;; esac
    fi
    for _B in "$DIR" "$MDIR"; do
      if [ -f "$_B/$_N" ]; then
        sysupd_recovery_emit "$_B/$_N" "$_MODE"
        _SEEN="$_SEEN$_N "
        break
      fi
    done
  done
  for _B in "$DIR" "$MDIR"; do
    [ -d "$_B" ] || continue
    for _F in "$_B"/*.img; do
      [ -f "$_F" ] || continue
      _N=${_F##*/}
      case "$_N" in recovery_a.img|recovery_b.img) continue ;; esac
      recovery_candidate_ok "$_F" || continue
      case "$_SEEN" in *" $_N "*) continue ;; esac
      _SEEN="$_SEEN$_N "
      sysupd_recovery_emit "$_F" "$_MODE"
    done
  done
}

sysupd_recovery_emit() {
  if [ "$2" = types ]; then
    _ET=$(recovery_identify "$1" 2>/dev/null) || _ET=Unknown
    [ -n "$_ET" ] || _ET=Unknown
    printf '%s|' "$_ET"
  else
    printf '%s|' "$1"
  fi
}

# Patched boot images that can be written to the slot that received the OTA.
# The same physical file is listed once even when both folder paths resolve.
sysupd_boot_list() {
  _SEEN=' '
  for _P in 'apatch-on-*.img' 'apatch*.img' 'magisk_patched*.img' \
            'magisk*.img' 'kernelsu*.img' 'ksu*.img' 'rooted*.img' \
            'boot-patched*.img' 'boot_patched*.img' 'patched*.img'; do
    for _B in "$DIR" "$MDIR"; do
      for _F in "$_B"/$_P; do
        [ -f "$_F" ] || continue
        case "$_F" in *' '*) continue ;; esac
        _N=${_F##*/}
        case "$_SEEN" in *" $_N "*) continue ;; esac
        _SEEN="$_SEEN$_N "
        printf '%s|' "$_F"
      done
    done
  done
  if [ -f "$ROOT/images/boot-on.img" ]; then
    printf '%s|' "$ROOT/images/boot-on.img"
  fi
}

# Validate a crDroid A/B OTA ZIP and print the payload offsets update_engine
# needs. Rejects metadata that does not name this device.
sysupd_meta() {
  _Z=$1
  [ -f "$_Z" ] && [ -r "$_Z" ] || return 1
  unzip -l "$_Z" 2>/dev/null | grep -q 'payload.bin' || return 1
  unzip -l "$_Z" 2>/dev/null | grep -q 'payload_properties.txt' || return 1
  _M=$(unzip -p "$_Z" META-INF/com/android/metadata 2>/dev/null | tr -d '\r')
  [ -n "$_M" ] || return 1
  printf '%s\n' "$_M" | grep -qx 'ota-type=AB' || return 1
  _PRE=$(printf '%s\n' "$_M" | sed -n 's/^pre-device=//p' | head -1)
  [ -n "$_PRE" ] || return 1
  # The pre-device codename differs per ROM (e.g. `kebab` vs `OnePlus8T`).
  # Match any identity property, case-insensitively.
  _PM=$(printf '%s' "$_PRE" | tr 'A-Z' 'a-z')
  _MATCH=
  for _P in ro.product.device ro.crdroid.device ro.lineage.device ro.build.product ro.product.name ro.product.model; do
    _PV=$(getprop "$_P" 2>/dev/null)
    [ -n "$_PV" ] || continue
    _PL=$(printf '%s' "$_PV" | tr 'A-Z' 'a-z')
    [ "$_PL" = "$_PM" ] && { _MATCH=1; break; }
  done
  [ -n "$_MATCH" ] || return 1
  _FILES=$(printf '%s\n' "$_M" | sed -n 's/^ota-streaming-property-files=//p' | head -1)
  [ -n "$_FILES" ] || _FILES=$(printf '%s\n' "$_M" | sed -n 's/^ota-property-files=//p' | head -1)
  [ -n "$_FILES" ] || return 1
  _POFF=$(printf '%s\n' "$_FILES" | tr ',' '\n' | awk -F: '$1=="payload.bin" {print $2; exit}')
  _PSIZE=$(printf '%s\n' "$_FILES" | tr ',' '\n' | awk -F: '$1=="payload.bin" {print $3; exit}')
  _HOFF=$(printf '%s\n' "$_FILES" | tr ',' '\n' | awk -F: '$1=="payload_properties.txt" {print $2; exit}')
  _HSIZE=$(printf '%s\n' "$_FILES" | tr ',' '\n' | awk -F: '$1=="payload_properties.txt" {print $3; exit}')
  for _N in "$_POFF" "$_PSIZE" "$_HOFF" "$_HSIZE"; do
    case "$_N" in ''|*[!0-9]*) return 1 ;; esac
  done
  [ "$_POFF" -gt 0 ] 2>/dev/null || return 1
  [ "$_PSIZE" -gt 0 ] 2>/dev/null || return 1
  [ "$_HSIZE" -gt 0 ] 2>/dev/null || return 1
  # Bound the offsets against the real ZIP size so a malformed metadata line
  # cannot make update_engine or dd read outside the file.
  _ZSZ=$(stat -c %s "$_Z" 2>/dev/null)
  case "$_ZSZ" in ''|*[!0-9]*) return 1 ;; esac
  [ $((_POFF + _PSIZE)) -le "$_ZSZ" ] 2>/dev/null || return 1
  [ $((_HOFF + _HSIZE)) -le "$_ZSZ" ] 2>/dev/null || return 1
  _POST_TS=$(printf '%s\n' "$_M" | sed -n 's/^post-timestamp=//p' | head -1)
  _POST_SPL=$(printf '%s\n' "$_M" | sed -n 's/^post-security-patch-level=//p' | head -1)
  printf 'PAYLOAD_OFF=%s PAYLOAD_SIZE=%s PROPS_OFF=%s PROPS_SIZE=%s POST_TS=%s POST_SPL=%s\n' \
    "$_POFF" "$_PSIZE" "$_HOFF" "$_HSIZE" "${_POST_TS:-0}" "${_POST_SPL:-}"
}

# Compare a candidate ZIP against the installed build.
#   _DG=0  normal update
#   _DG=1  downgrade: older build with the installed or a newer SPL
#   _DG=2  rejected: lower SPL, or a downgrade that cannot be verified
# The security patch level is the anti-rollback gate. A build that is older
# but carries the same or a newer SPL is a legal downgrade.
sysupd_eval_build() {
  _PTS=$(printf '%s\n' "$1" | sed -n 's/.*POST_TS=\([0-9]*\).*/\1/p')
  _SPL=$(printf '%s\n' "$1" | sed -n 's/.*POST_SPL=\([^ ]*\).*/\1/p')
  case "$_PTS" in ''|*[!0-9]*) _PTS=0 ;; esac
  _CUR=$(getprop ro.build.date.utc 2>/dev/null)
  case "$_CUR" in ''|*[!0-9]*) _CUR=0 ;; esac
  _INST_SPL=$(installed_spl)
  _DG=0
  if [ -n "$_SPL" ] && [ -n "$_INST_SPL" ]; then
    # A lower SPL is an anti-rollback risk, even when the build timestamp is
    # equal or newer.
    awk -v a="$_SPL" -v b="$_INST_SPL" 'BEGIN{exit !(a<b)}' && _DG=2
  fi
  if [ "$_DG" -eq 0 ] && [ "$_PTS" -gt 0 ] && [ "$_PTS" -lt "$_CUR" ] 2>/dev/null; then
    # An older build is accepted when its SPL can be compared and is not
    # lower than the installed one.
    if [ -n "$_SPL" ] && [ -n "$_INST_SPL" ]; then
      _DG=1
    else
      _DG=2
    fi
  fi
}

# Make the target slot active so the next reboot boots the new build.
# update_engine asks the boot control HAL to switch on reboot, but that switch
# can fail on devices without a working HAL. The slot number convention is
# read back from the tool instead of being guessed.
sysupd_activate_slot() {
  _S=$1
  case "$_S" in a|b) ;; *) return 1 ;; esac
  _C=
  for _P in /system/bin/bootctl /vendor/bin/bootctl /system/bin/bootctl.sh; do
    [ -x "$_P" ] && { _C=$_P; break; }
  done
  [ -n "$_C" ] || return 1
  _NOW=$("$_C" get-current-slot 2>/dev/null | tr -d '\r\n ')
  _NOW=$(printf '%s' "$_NOW" | sed 's/.*:[[:space:]]*//')
  case "$_NOW" in
    0*|a*|_a*) _NOW=0 ;;
    1*|b*|_b*) _NOW=1 ;;
    *) return 1 ;;
  esac
  case "$_S" in
    a) _WANT=0 ;;
    b) _WANT=1 ;;
  esac
  # Only ever activate the slot that is not current, so a wrong target cannot
  # make the running slot unbootable.
  [ "$_NOW" != "$_WANT" ] || return 1
  "$_C" set-active-boot-slot "$_WANT" >/dev/null 2>&1 && return 0
  "$_C" set-active "$_WANT" >/dev/null 2>&1 || return 1
  return 0
}

# Read only pre-check for the WebUI. Reports what a flash would do before the
# user confirms, so an unusable ZIP never reaches the writer.
sysupd_meta_info() {
  _Z=$1
  [ -n "$_Z" ] || payload_fail "SYSUPD_SOURCE_MISSING"
  case "$_Z" in
    /sdcard/Download/*|/data/media/0/Download/*|/data/crdroid_updates/*|/data/lineageos_updates/*) ;;
    *) payload_fail "SYSUPD_BAD_TARGET" ;;
  esac
  case "$_Z" in
    *..*|*'|'*|*';'*|*'&'*|*"'"*|*'
'*|*"
"*) payload_fail "SYSUPD_BAD_TARGET" ;;
  esac
  [ -f "$_Z" ] || payload_fail "SYSUPD_SOURCE_MISSING"
  _META=$(sysupd_meta "$_Z") || payload_fail "SYSUPD_INVALID"
  sysupd_eval_build "$_META"
  _SLOT=$(inactive_slot) || _SLOT=none
  _RSPL=$(printf '%s\n' "$_META" | sed -n 's/.*POST_SPL=\([^ ]*\).*/\1/p')
  [ -n "$_RSPL" ] || _RSPL=none
  _INST=$(installed_spl)
  [ -n "$_INST" ] || _INST=none
  _RTS=$(printf '%s\n' "$_META" | sed -n 's/.*POST_TS=\([0-9]*\).*/\1/p')
  [ -n "$_RTS" ] || _RTS=0
  timeline_log sysupd meta check slot=$_SLOT dg=$_DG spl=$_RSPL inst=$_INST
  say "OK=1 SLOT=$_SLOT DG=$_DG SPL=$_RSPL INST_SPL=$_INST POST_TS=$_RTS"
}

sysupd_start() {
  _Z=$1
  if [ "$SU_MODE" != lineage ]; then
    crdroid_detected || payload_fail "SYSUPD_NO_CRDROID"
  fi
  [ -n "$_Z" ] || payload_fail "SYSUPD_SOURCE_MISSING"
  case "$_Z" in
    /sdcard/Download/*|/data/media/0/Download/*|/data/crdroid_updates/*|/data/lineageos_updates/*) ;;
    *) payload_fail "SYSUPD_BAD_TARGET" ;;
  esac
  case "$_Z" in
    *..*|*'|'*|*';'*|*'&'*|*"'"*|*'
'*|*"
"*) payload_fail "SYSUPD_BAD_TARGET" ;;
  esac
  [ -f "$_Z" ] || payload_fail "SYSUPD_SOURCE_MISSING"
  _META=$(sysupd_meta "$_Z") || payload_fail "SYSUPD_INVALID"
  _CLIENT_BIN=
  for _P in /system/bin/update_engine_client /vendor/bin/update_engine_client; do
    [ -x "$_P" ] && { _CLIENT_BIN=$_P; break; }
  done
  [ -n "$_CLIENT_BIN" ] || payload_fail "SYSUPD_NO_CLIENT"
  _SLOT=$(inactive_slot) || payload_fail "NO_SLOT"
  case "$_SLOT" in a|b) ;; *) payload_fail "NO_SLOT" ;; esac
  command -v setsid >/dev/null 2>&1 || payload_fail "SYSUPD_NO_SETSID"
  mkdir -p "$SU_WORK" 2>/dev/null || payload_fail "SYSUPD_WORK_FAILED"
  rm -f "$SU_DONE" 2>/dev/null
  _POFF=$(printf '%s\n' "$_META" | sed -n 's/.*PAYLOAD_OFF=\([0-9]*\).*/\1/p')
  _PSIZE=$(printf '%s\n' "$_META" | sed -n 's/.*PAYLOAD_SIZE=\([0-9]*\).*/\1/p')
  _HOFF=$(printf '%s\n' "$_META" | sed -n 's/.*PROPS_OFF=\([0-9]*\).*/\1/p')
  _HSIZE=$(printf '%s\n' "$_META" | sed -n 's/.*PROPS_SIZE=\([0-9]*\).*/\1/p')
  _PTS=$(printf '%s\n' "$_META" | sed -n 's/.*POST_TS=\([0-9]*\).*/\1/p')
  _SPL=$(printf '%s\n' "$_META" | sed -n 's/.*POST_SPL=\([^ ]*\).*/\1/p')
  case "$_SPL" in *[!A-Za-z0-9._-]*) payload_fail "SYSUPD_INVALID" ;; esac
  case "$_PTS" in ''|*[!0-9]*) _PTS=0 ;; esac
  [ "$_PTS" -gt 0 ] 2>/dev/null || payload_fail "SYSUPD_INVALID"
  # Only the installed security patch level or a newer one may be flashed.
  # An older build with the same SPL is a legal downgrade.
  sysupd_eval_build "$_META"
  [ "$_DG" = 2 ] && payload_fail "SYSUPD_OLD_BUILD"
  _OLD=0
  [ "$_DG" = 1 ] && _OLD=1
  {
    printf "JOB_ZIP='%s'\n" "$_Z"
    printf 'JOB_OFF=%s\nJOB_SIZE=%s\nJOB_HOFF=%s\nJOB_HSIZE=%s\nJOB_SLOT=%s\n' \
      "$_POFF" "$_PSIZE" "$_HOFF" "$_HSIZE" "$_SLOT"
    printf "JOB_OLD=%s\nJOB_SPL=%s\n" "$_OLD" "$_SPL"
  } > "$SU_WORK/job" 2>/dev/null || payload_fail "SYSUPD_WORK_FAILED"
  rm -f "$SU_STATE" "$SU_WORK/client.pid" "$SU_WORK/cancelled" 2>/dev/null
  _VA=$(slot)
  sysupd_log "${SU_LOG_LABEL:-ota} start target=$_SLOT active=${_VA#_} zip=$_Z ts=$_PTS spl=$_SPL dg=$_DG"
  setsid sh "$0" "${SU_WORKER:-sysupd-worker}" "$SU_WORK/job" </dev/null >/dev/null 2>&1 &
  _WP=$!
  # Publish the worker PID immediately so a concurrent start or cancel sees a
  # live busy state instead of an empty-PID record.
  sysupd_status running 0 starting "$_SLOT" "$_WP" || payload_fail "SYSUPD_WORK_FAILED"
  say "STARTED=1"
}

# Prefer the APatch resetprop, then Magisk and KernelSU. update_engine reads
# these properties at apply time, so they only need to be adjusted for the
# duration of the worker.
sysupd_resetprop() {
  for _R in "$(command -v resetprop 2>/dev/null)" \
            /data/adb/ap/bin/resetprop /data/adb/magisk/resetprop \
            /data/adb/ksu/bin/resetprop; do
    [ -n "$_R" ] && [ -x "$_R" ] && { printf '%s' "$_R"; return 0; }
  done
  return 1
}

sysupd_restore_props() {
  [ "${_SU_PROP_SET:-0}" = 1 ] || return 0
  [ -n "${_SU_RP:-}" ] || { _SU_PROP_SET=0; return 0; }
  [ "${_SU_CH_SPL:-0}" = 1 ] && \
    "$_SU_RP" -n ro.build.version.security_patch "$_SU_OLD_SPL" 2>/dev/null
  [ "${_SU_CH_DBG:-0}" = 1 ] && \
    "$_SU_RP" -n ro.debuggable "$_SU_OLD_DBG" 2>/dev/null
  [ "${_SU_CH_ALLOW:-0}" = 1 ] && \
    "$_SU_RP" -n ro.ota.allow_downgrade "$_SU_OLD_ALLOW" 2>/dev/null
  _SU_PROP_SET=0
  :
}

sysupd_worker() {
  _JOB=$1
  [ -f "$_JOB" ] || return 1
  # Read the job file without sourcing it, so no injected shell code can run.
  _ZIP=$(sed -n "s/^JOB_ZIP='\(.*\)'$/\1/p" "$_JOB")
  _OFF=$(sed -n 's/^JOB_OFF=\(.*\)$/\1/p' "$_JOB")
  _SIZE=$(sed -n 's/^JOB_SIZE=\(.*\)$/\1/p' "$_JOB")
  _HOFF=$(sed -n 's/^JOB_HOFF=\(.*\)$/\1/p' "$_JOB")
  _HSIZE=$(sed -n 's/^JOB_HSIZE=\(.*\)$/\1/p' "$_JOB")
  _TARGET=$(sed -n 's/^JOB_SLOT=\(.*\)$/\1/p' "$_JOB")
  _OLD=$(sed -n 's/^JOB_OLD=\(.*\)$/\1/p' "$_JOB")
  _SPL=$(sed -n 's/^JOB_SPL=\(.*\)$/\1/p' "$_JOB")
  _OLD=${_OLD:-0}
  _ZSIZE=$(stat -c '%s' "$_ZIP" 2>/dev/null) || _ZSIZE=0
  SU_SIZE=$_ZSIZE
  mkdir -p "$SU_WORK" 2>/dev/null || return 1
  trap 'sysupd_restore_props' 0
  trap 'sysupd_restore_props; exit 143' 1 2 15
  sysupd_status running 0 starting "$_TARGET" "$$" || return 1
  _RUNTIME_SPL=$(getprop ro.build.version.security_patch 2>/dev/null)
  if [ -n "$_SPL" ] && [ "$_SPL" != "$_RUNTIME_SPL" ]; then
    # update_engine compares the runtime security patch level with the target
    # build. Align it with the payload so the comparison uses the SPL of the
    # ROM that is really installed.
    _SU_RP=$(sysupd_resetprop) || {
      sysupd_status failed 0 SYSUPD_PROP_FAILED "$_TARGET"
      return 1
    }
    _SU_OLD_SPL=$_RUNTIME_SPL
    _SU_CH_SPL=1
    "$_SU_RP" -n ro.build.version.security_patch "$_SPL" 2>/dev/null || {
      sysupd_status failed 0 SYSUPD_PROP_FAILED "$_TARGET"
      return 1
    }
    _SU_PROP_SET=1
  fi
  if [ "$_OLD" = 1 ]; then
    [ -n "${_SU_RP:-}" ] || _SU_RP=$(sysupd_resetprop) || {
      sysupd_status failed 0 SYSUPD_PROP_FAILED "$_TARGET"
      return 1
    }
    _SU_OLD_DBG=$(getprop ro.debuggable 2>/dev/null)
    if [ "$_SU_OLD_DBG" != 1 ]; then
      "$_SU_RP" -n ro.debuggable 1 2>/dev/null || {
        sysupd_status failed 0 SYSUPD_PROP_FAILED "$_TARGET"
        return 1
      }
      _SU_CH_DBG=1
      _SU_PROP_SET=1
    fi
    _SU_OLD_ALLOW=$(getprop ro.ota.allow_downgrade 2>/dev/null)
    if [ "$_SU_OLD_ALLOW" != true ]; then
      "$_SU_RP" -n ro.ota.allow_downgrade true 2>/dev/null || {
        sysupd_status failed 0 SYSUPD_PROP_FAILED "$_TARGET"
        return 1
      }
      _SU_CH_ALLOW=1
      _SU_PROP_SET=1
    fi
    sysupd_status running 0 preparing "$_TARGET" "$$"
  fi
  : > "$SU_LOG" 2>/dev/null
  dd if="$_ZIP" bs=1 skip="$_HOFF" count="$_HSIZE" \
    of="$SU_WORK/props" 2>/dev/null || {
    sysupd_status failed 0 PROPS_READ "$_TARGET"; return 1; }
  _HEADERS=$(cat "$SU_WORK/props" 2>/dev/null)
  case "$_HEADERS" in
    *FILE_HASH=*) ;;
    *) sysupd_status failed 0 PROPS_INVALID "$_TARGET"; return 1 ;;
  esac
  # update_engine opens the payload itself. /sdcard is a fuse mount it cannot
  # read, so stage those ZIPs into /data/ota_package first.
  _APPLY=$_ZIP
  _STAGED=
  case "$_ZIP" in
    /data/ota_package/*|/data/crdroid_updates/*) ;;
    *)
      _APPLY=$SU_STAGE
      _STAGED=1
      sysupd_status running 0 staging "$_TARGET" "$$"
      rm -f "$_APPLY" 2>/dev/null
      mkdir -p /data/ota_package 2>/dev/null || {
        sysupd_status failed 0 STAGE_FAILED "$_TARGET"
        return 1
      }
      cp -f "$_ZIP" "$_APPLY" 2>/dev/null || {
        rm -f "$_APPLY" 2>/dev/null
        sysupd_status failed 0 STAGE_FAILED "$_TARGET"
        return 1
      }
      chmod 644 "$_APPLY" 2>/dev/null
      chcon u:object_r:ota_package_file:s0 "$_APPLY" 2>/dev/null || :
      ;;
  esac
  /system/bin/update_engine_client \
    --payload="file://$_APPLY" --offset="$_OFF" --size="$_SIZE" \
    --headers="$_HEADERS" --update --follow > "$SU_LOG" 2>&1 &
  _CLIENT=$!
  printf '%s\n' "$_CLIENT" > "$SU_WORK/client.pid" 2>/dev/null
  _PCT=0
  _DETAIL=starting
  _RESULT=
  while kill -0 "$_CLIENT" 2>/dev/null; do
    _LINE=$(grep 'onStatusUpdate' "$SU_LOG" 2>/dev/null | tail -1)
    if [ -n "$_LINE" ]; then
      _CODE=$(printf '%s\n' "$_LINE" | sed -n 's/.*(\([0-9][0-9]*\)), *[0-9.]*).*/\1/p')
      _FRAC=$(printf '%s\n' "$_LINE" | sed -n 's/.*), *\([0-9.][0-9.]*\)).*/\1/p')
      case "$_LINE" in
        *UPDATED_NEED_REBOOT*) _RESULT=ok ;;
        *REPORTING_ERROR_EVENT*|*ATTEMPTING_ROLLBACK*) _RESULT=fail ;;
      esac
      case "$_CODE" in
        6) _RESULT=ok ;;
        7|8) _RESULT=fail ;;
      esac
      if [ -n "$_FRAC" ]; then
        _PCT=$(awk -v f="$_FRAC" 'BEGIN {
          p = int(f * 100 + 0.5)
          if (p < 0) p = 0
          if (p > 100) p = 100
          printf "%d", p
        }')
      fi
      _NAME=$(printf '%s\n' "$_LINE" | sed -n 's/.*\(UPDATE_STATUS_[A-Z_]*\).*/\1/p')
      [ -n "$_NAME" ] && _DETAIL=$_NAME
      sysupd_status running "$_PCT" "$_DETAIL" "$_TARGET" "$$"
    fi
    sleep 1
  done
  wait "$_CLIENT" 2>/dev/null
  rm -f "$SU_WORK/client.pid" 2>/dev/null
  # A cancel may have marked the job while the client was still shutting down.
  # Publish cancelled instead of letting the final failed/done write override
  # the cancel state.
  if [ -f "$SU_WORK/cancelled" ]; then
    timeline_log ${SU_LOG_LABEL:-ota} apply cancelled
    sysupd_status cancelled 0 cancelled "$_TARGET"
    return 0
  fi
  # The client may exit right after printing its final status line, so the
  # last in-loop poll can miss it. Re-read the log once after the client is
  # gone to catch a late UPDATED_NEED_REBOOT / error line.
  if [ "$_RESULT" != ok ]; then
    _FIN=$(grep 'onStatusUpdate' "$SU_LOG" 2>/dev/null | tail -1)
    if [ -n "$_FIN" ]; then
      case "$_FIN" in
        *UPDATED_NEED_REBOOT*) _RESULT=ok ;;
        *REPORTING_ERROR_EVENT*|*ATTEMPTING_ROLLBACK*) _RESULT=fail ;;
      esac
      _FC=$(printf '%s\n' "$_FIN" | sed -n 's/.*(\([0-9][0-9]*\)), *[0-9.]*).*/\1/p')
      case "$_FC" in
        6) _RESULT=ok ;;
        7|8) _RESULT=fail ;;
      esac
    fi
  fi
  if [ "$_RESULT" != ok ]; then
    _ERR=$(sed -n 's/.*onPayloadApplicationComplete(ErrorCode::\([A-Za-z0-9_]*\).*/\1/p' "$SU_LOG" 2>/dev/null | tail -1)
    [ -n "$_ERR" ] && _DETAIL=$_ERR
  fi
  [ -n "$_STAGED" ] && rm -f "$SU_STAGE" 2>/dev/null
  _FINAL=fail
  [ "$_RESULT" = ok ] && _FINAL=ok
  [ "$_RESULT" = fail ] && _FINAL=fail
  if [ "$_FINAL" = ok ] && grep -q 'kUpdatedButNotActive' "$SU_LOG" 2>/dev/null; then
    # The payload was written but the new slot was not made active. Activate
    # it here, otherwise the next reboot would stay on the old slot.
    if sysupd_activate_slot "$_TARGET"; then
      _DETAIL=SLOT_ACTIVATED
    else
      _FINAL=notactive
    fi
  fi
  if [ "$_FINAL" = ok ]; then
    # update_engine marks the slot for the next reboot. Set it explicitly as
    # well, so the reboot always lands in the slot that received the OTA.
    if sysupd_activate_slot "$_TARGET"; then _DETAIL=SLOT_ACTIVATED; fi
    printf '%s\n' "$_TARGET" > "$SU_DONE" 2>/dev/null
    _VA=$(slot)
    sysupd_log "${SU_LOG_LABEL:-ota} done target=$_TARGET active=${_VA#_} detail=$_DETAIL log=$SU_LOG"
    timeline_log ${SU_LOG_LABEL:-ota} apply ok target=$_TARGET detail=$_DETAIL
    payload_cache_clear
    sysupd_status done 100 UPDATED_NEED_REBOOT "$_TARGET"
    return 0
  fi
  if [ "$_FINAL" = notactive ]; then
    printf '%s\n' "$_TARGET" > "$SU_DONE" 2>/dev/null
    timeline_log ${SU_LOG_LABEL:-ota} apply notactive target=$_TARGET
    sysupd_status notactive 100 SYSUPD_NOT_ACTIVE "$_TARGET"
    return 1
  fi
  _LAST=$(sed -n 's/.*PCT=\([0-9][0-9]*\).*/\1/p' "$SU_STATE" 2>/dev/null)
  [ -n "$_LAST" ] && _PCT=$_LAST
  timeline_log ${SU_LOG_LABEL:-ota} apply failed detail=$_DETAIL target=$_TARGET
  sysupd_status failed "$_PCT" "$_DETAIL" "$_TARGET"
  return 1
}

sysupd_cancel() {
  sysupd_busy || payload_fail "SYSUPD_IDLE"
  : > "$SU_WORK/cancelled" 2>/dev/null
  /system/bin/update_engine_client --cancel >/dev/null 2>&1 || :
  _CL=$(cat "$SU_WORK/client.pid" 2>/dev/null)
  [ -n "$_CL" ] && kill -TERM "$_CL" 2>/dev/null
  _WP=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$SU_STATE" 2>/dev/null)
  [ -n "$_WP" ] && kill -TERM "$_WP" 2>/dev/null
  rm -f "$SU_STAGE" 2>/dev/null
  rm -f "$SU_WORK/client.pid" 2>/dev/null
  # If the worker already published a successful apply (done marker exists),
  # do not overwrite it with cancelled: the flash really succeeded. Report the
  # target from the done marker instead of the now-stale inactive slot.
  _DONE_SLOT=$(cat "$SU_DONE" 2>/dev/null)
  if [ -n "$_DONE_SLOT" ]; then
    timeline_log ${SU_LOG_LABEL:-ota} apply cancelled-after-done target=$_DONE_SLOT
    sysupd_status done 100 UPDATED_NEED_REBOOT "$_DONE_SLOT"
  else
    timeline_log ${SU_LOG_LABEL:-ota} apply cancelled
    sysupd_status cancelled 0 cancelled "$(inactive_slot)"
  fi
  say "CANCELLED=1"
}

ota_worker() {
  U="$1" F="$2" H="$3" Z="$4" T="$5" N="$6"
  if [ -n "${OTA_MIRROR:-}" ]; then U=$OTA_MIRROR; fi
  mkdir -p "$OTA_PARTS" 2>/dev/null || return 1
  rm -f "$OTA_PARTS"/* 2>/dev/null
  printf '%s\n' "$$" > "$OTA_PARTS/worker.pid"
  # A cancel that arrived between the start action and this worker must stop the
  # download instead of letting it run without a state the UI can cancel.
  if [ -f "${OTA_CANCEL_MARK:-$ROOT/.ota-cancelled}" ]; then
    ota_status cancelled 0 0 "$Z" "$N" cancelled
    rm -rf "$OTA_PARTS" 2>/dev/null
    [ -n "${OTA_LOCK_NAME:-}" ] && lock_release "$OTA_LOCK_NAME"
    return 1
  fi
  ota_status running 0 0 "$Z" "$N" starting || return 1
  case "$T" in ''|*[!0-9]*) T=4 ;; esac
  [ "$T" -ge 1 ] 2>/dev/null && [ "$T" -le 16 ] 2>/dev/null || T=4
  CHUNK=$(((Z + T - 1) / T))
  I=0
  START=0
  while [ "$I" -lt "$T" ] && [ "$START" -lt "$Z" ]; do
    END=$((START + CHUNK - 1))
    [ "$END" -ge "$Z" ] && END=$((Z - 1))
    curl -fLsS --retry 5 --retry-delay 2 --connect-timeout 20 --max-time 600 \
      -r "$START-$END" -o "$OTA_PARTS/part.$I" \
      -w '%{http_code}\n' "$U" > "$OTA_PARTS/code.$I" 2> "$OTA_PARTS/log.$I" &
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
      if read -r _PID < "$OTA_PARTS/pid.$J" 2>/dev/null &&
         kill -0 "$_PID" 2>/dev/null; then
        ALIVE=1
      fi
      J=$((J + 1))
    done
    GOT=0
    for _SZ in $(stat -c %s "$OTA_PARTS"/part.* 2>/dev/null); do
      case "$_SZ" in ''|*[!0-9]*) ;; *) GOT=$((GOT + _SZ)) ;; esac
    done
    PCT=$(awk -v g="$GOT" -v z="$Z" 'BEGIN {
      p = (z > 0) ? (g * 100 / z) : 0
      if (p > 100) p = 100
      printf "%d", p
    }')
    ota_status running "$PCT" "$GOT" "$Z" "$N" ranges
    # A cancel may arrive while curl runs; the marker is the authoritative
    # signal (TERM can be masked by curl), so check it each iteration.
    if [ -f "${OTA_CANCEL_MARK:-$ROOT/.ota-cancelled}" ]; then
      J=0
      while [ "$J" -lt "$R" ]; do
        read -r _CPID < "$OTA_PARTS/pid.$J" 2>/dev/null || _CPID=
        [ -n "$_CPID" ] && kill -TERM "$_CPID" 2>/dev/null
        J=$((J + 1))
      done
      wait 2>/dev/null
      rm -rf "$OTA_PARTS" 2>/dev/null
      ota_status cancelled 0 0 "$Z" "$N" cancelled
      [ -n "${OTA_LOCK_NAME:-}" ] && lock_release "$OTA_LOCK_NAME"
      return 1
    fi
    [ "$ALIVE" -eq 0 ] && break
    sleep 1
  done
  wait 2>/dev/null
  J=0
  while [ "$J" -lt "$R" ]; do
    read -r C < "$OTA_PARTS/code.$J" 2>/dev/null || C=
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
        rm -rf "$OTA_PARTS" 2>/dev/null
        ota_fail_status BAD_RANGE "$N" "$Z"
        return 1
      } ;;
      *) rm -rf "$OTA_PARTS" 2>/dev/null; ota_fail_status "HTTP_${C:-none}" "$N" "$Z"; return 1 ;;
    esac
    read -r A B < "$OTA_PARTS/range.$J"
    WANT=$((B - A + 1))
    S=$(stat -c %s "$OTA_PARTS/part.$J" 2>/dev/null)
    [ "$S" = "$WANT" ] || { rm -rf "$OTA_PARTS" 2>/dev/null; ota_fail_status PART_SIZE "$N" "$Z"; return 1; }
    J=$((J + 1))
  done
  rm -f "$F.tmp" 2>/dev/null
  : > "$F.tmp" || { rm -rf "$OTA_PARTS" 2>/dev/null; return 1; }
  J=0
  while [ "$J" -lt "$R" ]; do
    cat "$OTA_PARTS/part.$J" >> "$F.tmp" || { rm -f "$F.tmp" 2>/dev/null; rm -rf "$OTA_PARTS" 2>/dev/null; return 1; }
    J=$((J + 1))
  done
  S=$(stat -c %s "$F.tmp" 2>/dev/null)
  [ "$S" = "$Z" ] || { rm -f "$F.tmp" 2>/dev/null; rm -rf "$OTA_PARTS" 2>/dev/null; ota_fail_size "$N" "$Z"; return 1; }
  G=$(hash_file "$F.tmp")
  if [ -n "$H" ]; then
    [ "$G" = "$H" ] || { rm -f "$F.tmp" 2>/dev/null; rm -rf "$OTA_PARTS" 2>/dev/null; ota_fail_hash "$N" "$Z"; return 1; }
  fi
  mv -f "$F.tmp" "$F" || { rm -f "$F.tmp" 2>/dev/null; rm -rf "$OTA_PARTS" 2>/dev/null; return 1; }
  # Publish the final state before removing the worker pid dir, so a status poll
  # can never observe "running" without a live worker right after success.
  if [ -n "$H" ]; then
    ota_status done 100 "$Z" "$Z" "$N" sha256_ok
  else
    printf '%s  %s\n' "$G" "${F##*/}" > "$F.sha256" 2>/dev/null
    ota_status done 100 "$Z" "$Z" "$N" size_ok
  fi
  rm -rf "$OTA_PARTS" 2>/dev/null
  # The download lock is a lease to this worker; release it now that the final
  # state is published, so PID-reuse can never stale-block the next download.
  [ -n "${OTA_LOCK_NAME:-}" ] && lock_release "$OTA_LOCK_NAME"
  return 0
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
  grep -o '"[0-9][0-9.]*"[[:space:]]*:[[:space:]]*\[' "$LOS_DEVICES" \
    | sed -n 's/^"\([0-9][0-9.]*\)".*/\1/p' \
    | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

los_devices_for() {
  VER="$1"
  [ ! -s "$LOS_DEVICES" ] && los_devices_fetch || true
  _RAW=$(sed -n "s/.*\"$VER\"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p" "$LOS_DEVICES")
  if [ -n "$_RAW" ]; then
    printf '%s\n' "$_RAW" | tr ',' '\n' | tr -d '"' | sed '/^$/d'
    return 0
  fi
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
  _VT=0
  for VER in $VERS; do _VT=$((_VT+1)); done
  _VN=0
  fetch_progress "$LOS_FETCH_STATE" 0 "versions-0/$_VT"
  if [ -n "$WANT" ]; then
    SELV=$(printf '%s\n' "$VERS" | grep -x "$WANT")
    [ -n "$SELV" ] && VERS="$SELV"
  fi
  rm -f "$LOS_CACHE.tmp" "$LOS_BRANCH_TMP" 2>/dev/null
  printf '{\n  "response": [\n' > "$LOS_CACHE.tmp" || return 1
  FIRST=1
  FOUND=0
  for VER in $VERS; do
    _VN=$((_VN+1))
    _PCT=$((5 + 95 * _VN / _VT))
    fetch_progress "$LOS_FETCH_STATE" "$_PCT" "versions-$_VN/$_VT"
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
  # See ota_fetch: publish the final state of a synchronous fetch.
  printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
}

los_fetch_worker() {
  DEV="$1"; WANT="$2"
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
  if los_fetch "$DEV" "$WANT"; then
    printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
  else
    printf 'STATE=failed PCT=0 DETAIL=OTA_FETCH_FAILED PID=%s\n' "$$" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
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


# --- GApps downloader (MindTheGapps and NikGapps, metadata + ranged download) -
# Only metadata is fetched while listing. Downloads reuse the verified OTA
# range engine and never flash or reboot.
GAPPS_KEY="$ROOT/gapps.key"
GAPPS_META="$ROOT/gapps-meta"
GAPPS_VARIANTS="$ROOT/gapps-variants"
GAPPS_FETCH_STATE="$DIR/.gapps-fetch-status"
GAPPS_STATE="$DIR/.gapps-status"
GAPPS_PARTS="$DIR/.gapps-parts"

gapps_fail() {
  printf 'ERROR=%s\n' "$1"
  exit 1
}

gapps_device() {
  D=$(getprop ro.crdroid.device 2>/dev/null)
  [ -n "$D" ] || D=$(getprop ro.product.device 2>/dev/null)
  [ -n "$D" ] || return 1
  printf '%s' "$(ota_safe "$D")"
}

gapps_android() {
  V=$(getprop ro.build.version.release 2>/dev/null)
  [ -n "$V" ] || return 1
  case "$V" in *.*) V=${V%%.*} ;; esac
  printf '%s' "$(ota_safe "$V")"
}

gapps_arch() {
  A=$(getprop ro.product.cpu.abi 2>/dev/null)
  case "$A" in
    arm64*) printf 'arm64' ;;
    arm*) printf 'arm' ;;
    x86_64) printf 'x86_64' ;;
    x86) printf 'x86' ;;
    *) printf 'arm64' ;;
  esac
}

gapps_abi() {
  A=$(getprop ro.product.cpu.abi 2>/dev/null)
  printf '%s' "$(ota_safe "${A:-unknown}")"
}

gapps_rom() {
  _V=$(getprop ro.crdroid.version 2>/dev/null)
  if [ -n "$_V" ]; then
    printf 'crDroid %s' "$(ota_safe "$_V")"
    return 0
  fi
  _V=$(getprop ro.lineage.version 2>/dev/null)
  [ -n "$_V" ] || _V=$(getprop ro.lineage.build.version 2>/dev/null)
  if [ -n "$_V" ]; then
    printf 'LineageOS %s' "$(ota_safe "$_V")"
    return 0
  fi
  printf 'Android %s' "$(gapps_android 2>/dev/null || printf 'unknown')"
}

gapps_month_num() {
  case "$1" in
    Jan) printf '01' ;; Feb) printf '02' ;; Mar) printf '03' ;;
    Apr) printf '04' ;; May) printf '05' ;; Jun) printf '06' ;;
    Jul) printf '07' ;; Aug) printf '08' ;; Sep) printf '09' ;;
    Oct) printf '10' ;; Nov) printf '11' ;; Dec) printf '12' ;;
    *) return 1 ;;
  esac
}

gapps_month_name() {
  case "$1" in
    01) printf 'Jan' ;; 02) printf 'Feb' ;; 03) printf 'Mar' ;;
    04) printf 'Apr' ;; 05) printf 'May' ;; 06) printf 'Jun' ;;
    07) printf 'Jul' ;; 08) printf 'Aug' ;; 09) printf 'Sep' ;;
    10) printf 'Oct' ;; 11) printf 'Nov' ;; 12) printf 'Dec' ;;
    *) return 1 ;;
  esac
}

gapps_mind_versions_fetch() {
  _A="$1"
  _T="$ROOT/.gapps-mind-repos.json"
  mkdir -p "$ROOT" 2>/dev/null || return 1
  curl -fLsS -H 'Accept: application/vnd.github+json' --connect-timeout 15 \
    --max-time 60 -o "$_T.tmp.$$" \
    'https://api.github.com/users/MindTheGapps/repos?per_page=100' || return 1
  [ -s "$_T.tmp.$$" ] || return 1
  mv -f "$_T.tmp.$$" "$_T" 2>/dev/null || return 1
  sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_T" |
    grep -E "^[0-9]+(\.[0-9]+)*\.0-${_A}$" |
    sed "s/\.0-${_A}$//; s/\.0$//" |
    sort -t. -k1,1nr -k2,2nr | uniq
}

gapps_nik_versions_fetch() {
  _J=$(gapps_nik_index) || return 1
  awk '
    /"latest"[[:space:]]*:[[:space:]]*\{/ { f = 1; next }
    f && /"releases"[[:space:]]*:[[:space:]]*[\[{]/ { exit }
    f && match($0, /"[0-9]+(\.[0-9]+)*"[[:space:]]*:/) {
      s = substr($0, RSTART, RLENGTH)
      gsub(/[^0-9.]/, "", s)
      if (s != "") print s
    }
  ' "$_J" | sort -t. -k1,1nr -k2,2nr
}

# Load the NikGapps release index (GitHub raw, GitLab API fallback),
# cached 24 h. Prints the cache file path. SourceForge HTML is not used.
gapps_nik_index() {
  _T="$ROOT/.gapps-nik-index.json"
  mkdir -p "$ROOT" 2>/dev/null || return 1
  if [ ! -s "$_T" ] || [ -n "$(find "$_T" -mmin +1440 2>/dev/null)" ]; then
    curl -fLsS --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" \
      'https://raw.githubusercontent.com/nikgapps/nikgapps-packages/main/releases/index.json' ||
    curl -fLsS --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" \
      'https://gitlab.com/api/v4/projects/85036487/repository/files/releases%2Findex.json/raw?ref=main' || {
        rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    [ -s "$_T.tmp.$$" ] || { rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    grep -q '"releases"' "$_T.tmp.$$" || { rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    mv -f "$_T.tmp.$$" "$_T" || return 1
  fi
  printf '%s' "$_T"
}

# Download and cache one release manifest from GitHub raw (GitLab fallback).
# Prints the cache file path.
gapps_nik_manifest() {
  _V="$1"
  _ID="$2"
  [ -n "$_ID" ] || return 1
  _T="$ROOT/.gapps-nik-man-$_V-$_ID.json"
  mkdir -p "$ROOT" 2>/dev/null || return 1
  _PATH="releases/android-$_V/arm64-v8a/stable/$_ID.json"
  if [ ! -s "$_T" ] || [ -n "$(find "$_T" -mmin +1440 2>/dev/null)" ]; then
    curl -fLsS --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" \
      "https://raw.githubusercontent.com/nikgapps/nikgapps-packages/main/$_PATH" ||
    {
      _PATHENC=$(printf '%s' "$_PATH" | sed 's#/#%2F#g')
      curl -fLsS --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" \
        "https://gitlab.com/api/v4/projects/85036487/repository/files/$_PATHENC/raw?ref=main"
    } || { rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    [ -s "$_T.tmp.$$" ] || { rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    grep -q '"sourceforge"' "$_T.tmp.$$" || { rm -f "$_T.tmp.$$"; [ -s "$_T" ] && printf '%s' "$_T" && return 0; return 1; }
    mv -f "$_T.tmp.$$" "$_T" || return 1
  fi
  printf '%s' "$_T"
}

# Find the cache manifest file whose release folder matches $2 for Android $1.
gapps_nik_manifest_for_folder() {
  _V="$1"
  _F="$2"
  _J=$(gapps_nik_index) || return 1
  _IDS=$(awk -v ver="$_V" '
    /"androidVersion"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"androidVersion"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); av = x; next
    }
    /"id"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"id"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); rid = x; next
    }
    av == ver && rid != "" && /"createdAt"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"createdAt"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); printf "%s\t%s\n", x, rid; rid = ""
    }
  ' "$_J" | sort -r | cut -f2)
  for _ID in $_IDS; do
    [ -n "$_ID" ] || continue
    _M=$(gapps_nik_manifest "$_V" "$_ID") || continue
    _URL=$(sed -n 's#.*"releaseFolderUrl"[[:space:]]*:[[:space:]]*"\([^"]*\)".*#\1#p' "$_M" | head -1)
    [ -n "$_URL" ] || continue
    case "${_URL%/}" in */"$_F") printf '%s' "$_M"; return 0 ;; esac
  done
  return 1
}

gapps_versions() {
  _VENDOR="$1"
  _A="$2"
  [ -n "$_A" ] || _A=$(gapps_arch)
  _C="$ROOT/gapps-versions-$_VENDOR-$_A"
  if [ ! -s "$_C" ] || [ -n "$(find "$_C" -mmin +1440 2>/dev/null)" ]; then
    case "$_VENDOR" in
      mindthegapps) gapps_mind_versions_fetch "$_A" > "$_C.tmp" || return 1 ;;
      nikgapps) gapps_nik_versions_fetch > "$_C.tmp" || return 1 ;;
      *) return 1 ;;
    esac
    [ -s "$_C.tmp" ] || { rm -f "$_C.tmp"; return 1; }
    mv -f "$_C.tmp" "$_C" || return 1
  fi
  _J='{"versions":['
  _SEP=
  while IFS= read -r _V; do
    [ -n "$_V" ] || continue
    _J="$_J$_SEP\"$(_jsonesc "$_V")\""
    _SEP=,
  done < "$_C"
  _J="$_J],\"current\":\"$(_jsonesc "$(gapps_android 2>/dev/null || printf '')")\"}"
  say_json "$_J"
}

gapps_mind_repo() {
  case "$1" in
    *.*.*) printf '%s-%s' "$1" "$2" ;;
    *.*) printf '%s.0-%s' "$1" "$2" ;;
    *) printf '%s.0.0-%s' "$1" "$2" ;;
  esac
}

# List all MindTheGapps releases for one version/arch as TSV rows
# TAG<TAB>DATE<TAB>ZIP<TAB>SIZE<TAB>URL, newest first (GitHub releases API,
# cached 24 h per repo).
gapps_mind_releases_fetch() {
  _V="$1"
  _A="$2"
  _REPO=$(gapps_mind_repo "$_V" "$_A")
  _T="$ROOT/.gapps-mind-rel-$_REPO"
  mkdir -p "$ROOT" 2>/dev/null || return 1
  if [ ! -s "$_T" ] || [ -n "$(find "$_T" -mmin +1440 2>/dev/null)" ]; then
    curl -fLsS -H 'Accept: application/vnd.github+json' --connect-timeout 15 \
      --max-time 60 -o "$_T.tmp.$$" \
      "https://api.github.com/repos/MindTheGapps/$_REPO/releases?per_page=100" || {
        rm -f "$_T.tmp.$$"; return 1; }
    [ -s "$_T.tmp.$$" ] || { rm -f "$_T.tmp.$$"; return 1; }
    grep -q '"tag_name"' "$_T.tmp.$$" || { rm -f "$_T.tmp.$$"; return 1; }
    mv -f "$_T.tmp.$$" "$_T"
  fi
  awk '
    /"tag_name"/ {
      tag=$0; sub(/^.*"tag_name"[[:space:]]*:[[:space:]]*"/, "", tag);
      sub(/".*$/, "", tag)
    }
    /"published_at"/ {
      pub=$0; sub(/^.*"published_at"[[:space:]]*:[[:space:]]*"/, "", pub);
      sub(/".*$/, "", pub); date=substr(pub,1,10)
    }
    /"name"[[:space:]]*:[[:space:]]*"[^"]*\.zip"/ {
      nm=$0; sub(/^.*"name"[[:space:]]*:[[:space:]]*"/, "", nm);
      sub(/".*$/, "", nm); f=1
    }
    f && /"size"[[:space:]]*:/ { sz=$0; gsub(/[^0-9]/, "", sz) }
    f && /"browser_download_url"[[:space:]]*:/ {
      u=$0; sub(/^.*"browser_download_url"[[:space:]]*:[[:space:]]*"/, "", u);
      sub(/".*$/, "", u)
      if (u ~ /\.zip$/) printf "%s\t%s\t%s\t%s\t%s\n", tag, date, nm, sz, u
      f=0
    }
  ' "$_T" | sort -t"$(printf '\t')" -k2,2r
}

gapps_mind_packages() {
  _C="$1"
  _A="$2"
  [ -n "$_C" ] || return 0
  _T="$ROOT/gapps-mind-tree-$_C.json"
  if [ ! -s "$_T" ]; then
    curl -fLsS -H 'Accept: application/vnd.github+json' --connect-timeout 15 \
      --max-time 60 -o "$_T.tmp.$$" \
      "https://api.github.com/repos/MindTheGapps/vendor_gapps/git/trees/$_C?recursive=1" || {
        rm -f "$_T.tmp.$$"; return 0; }
    [ -s "$_T.tmp.$$" ] || { rm -f "$_T.tmp.$$"; return 0; }
    grep -q '"tree"' "$_T.tmp.$$" || { rm -f "$_T.tmp.$$"; return 0; }
    mv -f "$_T.tmp.$$" "$_T" || return 0
  fi
  sed -n 's/.*"path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_T" |
    awk -F/ -v a="$_A" '
      ($1 == a || $1 == "common") && $2 == "proprietary" && $4 ~ /^(app|priv-app|apex)$/ {
        if ($4 == "apex") {
          n = $5
          sub(/\.apex\.[0-9][0-9]$/, "", n)
          print n
        } else if (NF >= 6 && $5 != "") {
          print $5
        }
      }
    ' | sort -u
}

gapps_mind_fetch() {
  _V="$1"
  _A="$2"
  _CAND="$_V"
  _REL="${3:-}"
  _REPO=$(gapps_mind_repo "$_CAND" "$_A")
  _T="$ROOT/.gapps-mind-release.json"
  if [ -n "$_REL" ] && [ "$_REL" != - ]; then
    _URL="https://api.github.com/repos/MindTheGapps/$_REPO/releases/tags/$_REL"
  else
    _URL="https://api.github.com/repos/MindTheGapps/$_REPO/releases/latest"
  fi
  if ! curl -fLsS -H 'Accept: application/vnd.github+json' \
       --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" "$_URL" 2>/dev/null; then
    # Android 12L is published as 12.1.0 while the build property says 12.
    if [ "$_A" = arm ] || [ "$_A" = arm64 ]; then
      case "$_V" in
        12) _REPO="12.1.0-$_A" ;;
        *) return 1 ;;
      esac
      _URL="https://api.github.com/repos/MindTheGapps/$_REPO/releases/latest"
      curl -fLsS -H 'Accept: application/vnd.github+json' \
        --connect-timeout 15 --max-time 60 -o "$_T.tmp.$$" "$_URL" 2>/dev/null || return 1
    else
      return 1
    fi
  fi
  [ -s "$_T.tmp.$$" ] || return 1
  mv -f "$_T.tmp.$$" "$_T" 2>/dev/null || return 1
  [ -s "$_T" ] && grep -q '"tag_name"' "$_T" || return 1
  fetch_progress "$GAPPS_FETCH_STATE" 35 "release"
  _TAG=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_T" | head -1)
  _PUB=$(sed -n 's/.*"published_at"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_T" | head -1)
  [ -n "$_TAG" ] || return 1
  _DATE=${_PUB%%T*}
  [ -n "$_DATE" ] || _DATE=$(printf '%s' "$_TAG" | sed -n 's/.*-\([0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]\)_.*/\1/p')
  [ -n "$_DATE" ] || _DATE=unknown
  _NAME=$(sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\.zip\)".*/\1/p' "$_T" | head -1)
  [ -n "$_NAME" ] || return 1
  _SIZE=$(awk '/"name"[[:space:]]*:[[:space:]]*"[^"]*\.zip"/ { f=1; next }
                f && /"size"[[:space:]]*:/ { gsub(/[^0-9]/, "", $0); print; exit }' "$_T")
  _DL=$(awk '/"name"[[:space:]]*:[[:space:]]*"[^"]*\.zip"/ { f=1; next }
             f && /"browser_download_url"[[:space:]]*:/ {
               s=$0; sub(/^[^"]*"browser_download_url"[[:space:]]*:[[:space:]]*"/, "", s);
               sub(/".*$/, "", s); print s; exit }' "$_T")
  _SHASH=$(awk '/"name"[[:space:]]*:[[:space:]]*"[^"]*\.zip\.sha256sum"/ { f=1; next }
                f && /"browser_download_url"[[:space:]]*:/ {
                  s=$0; sub(/^[^"]*"browser_download_url"[[:space:]]*:[[:space:]]*"/, "", s);
                  sub(/".*$/, "", s); print s; exit }' "$_T")
  [ -n "$_SIZE" ] && [ -n "$_DL" ] || return 1
  _SHA=
  if [ -n "$_SHASH" ]; then
    _SHA=$(curl -fLsS --connect-timeout 15 --max-time 40 "$_SHASH" 2>/dev/null |
      awk 'NR == 1 { print $1 }')
    case "$_SHA" in *[!0-9a-fA-F]*|'') _SHA= ;; esac
    [ "${#_SHA}" -eq 64 ] 2>/dev/null || _SHA=
  fi
  _COMMIT=$(sed -n 's#.*vendor_gapps/tree/\([0-9a-f]\{40\}\).*#\1#p' "$_T" | head -1)
  fetch_progress "$GAPPS_FETCH_STATE" 55 "packages"
  _PKGS=$(gapps_mind_packages "$_COMMIT" "$_A")
  _COUNT=$(printf '%s\n' "$_PKGS" | grep -c . 2>/dev/null)
  [ -n "$_COUNT" ] || _COUNT=0
  _PKGJOIN=$(printf '%s\n' "$_PKGS" | grep . | tr '\n' '|' | sed 's/|$//')
  GAPPS_REL_DATE=$_DATE
  GAPPS_REL_VERSION=$(printf '%s' "$_TAG" | sed 's/^MindTheGapps-//; s/-[0-9]\{8\}_[0-9]\{6\}$//' | sed "s/-${_A}$//")
  GAPPS_REL_TAG=$_TAG
  printf '1\tMindTheGapps\tMindTheGapps\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$_NAME" "${_SHA:--}" "$_SIZE" "$_DL" "$_COUNT" "${_PKGJOIN:--}"
}

# Release folders for one Android version, newest first (from the GitHub
# release index plus per-release manifests; no SourceForge HTML needed).
gapps_nik_releases() {
  _V="$1"
  _J=$(gapps_nik_index) || return 1
  _IDS=$(awk -v ver="$_V" '
    /"androidVersion"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"androidVersion"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); av = x; next
    }
    /"id"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"id"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); rid = x; next
    }
    av == ver && rid != "" && /"createdAt"[[:space:]]*:[[:space:]]*"/ {
      x = $0; sub(/^.*"createdAt"[[:space:]]*:[[:space:]]*"/, "", x);
      sub(/".*$/, "", x); printf "%s\t%s\n", x, rid; rid = ""
    }
  ' "$_J" | sort -r | cut -f2)
  for _ID in $_IDS; do
    [ -n "$_ID" ] || continue
    _M=$(gapps_nik_manifest "$_V" "$_ID") || continue
    _URL=$(sed -n 's#.*"releaseFolderUrl"[[:space:]]*:[[:space:]]*"\([^"]*\)".*#\1#p' "$_M" | head -1)
    [ -n "$_URL" ] || continue
    printf '%s\n' "${_URL%/}" | sed 's#.*/##'
  done
}

gapps_nik_pick_folder() {
  _V="$1"
  _BEST=$(gapps_nik_releases "$_V" | head -1)
  [ -n "$_BEST" ] || return 1
  printf '%s' "$_BEST"
}

gapps_nik_parse() {
  _M="$1"
  _A="$2"
  awk -v want_arch="$_A" '
    function quoted(line, key,   s) {
      if (key == "") {
        if (match(line, /"[^"]+"/)) return substr(line, RSTART + 1, RLENGTH - 2)
        return ""
      }
      if (match(line, "\"" key "\"[[:space:]]*:[[:space:]]*\"[^\"]*\"")) {
        s = substr(line, RSTART, RLENGTH)
        sub(/^"[^"]*"[[:space:]]*:[[:space:]]*"/, "", s)
        sub(/"$/, "", s)
        return s
      }
      return ""
    }
    function number(line, key,   s) {
      if (match(line, "\"" key "\"[[:space:]]*:[[:space:]]*[0-9]+")) {
        s = substr(line, RSTART, RLENGTH)
        sub(/^"[^"]*"[[:space:]]*:[[:space:]]*/, "", s)
        return s
      }
      return ""
    }
    function emit(   ord) {
      if (name == "") return
      ord = 99
      if (vid == "core") ord = 1
      else if (vid == "corego") ord = 2
      else if (vid == "basic") ord = 3
      else if (vid == "omni") ord = 4
      else if (vid == "stock") ord = 5
      else if (vid == "full") ord = 6
      else if (vid == "go") ord = 7
      if (ord == 99) { name = ""; return }
      printf "%d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", ord, vid, label, name, (sha == "" ? "-" : sha), (size == "" ? 0 : size), url, (cnt == "" ? 0 : cnt), (pkgs == "" ? "-" : pkgs)
      name = ""
    }
    BEGIN { name = ""; inp = 0 }
    /"path"[[:space:]]*:[[:space:]]*"[^"]*-signed\.zip"/ {
      emit()
      p = quoted($0, "path")
      name = ""; vid = ""; label = ""; sha = ""; size = ""; cnt = ""; url = ""; pkgs = ""
      if (p !~ /^NikGapps-(core|corego|basic|omni|stock|full|go)-/) next
      if (want_arch == "arm64" && p !~ /-arm64-/) next
      if (want_arch == "arm" && p !~ /-arm-/) next
      rest = p
      sub(/^NikGapps-/, "", rest)
      split(rest, parts, "-")
      vid = parts[1]
      label = vid
      if (vid == "corego") label = "Core Go"
      else if (vid == "go") label = "Go"
      else label = toupper(substr(label, 1, 1)) substr(label, 2)
      name = p
      next
    }
    name != "" && /"sha256"[[:space:]]*:/ { sha = quoted($0, "sha256") }
    name != "" && /"size"[[:space:]]*:/ { size = number($0, "size") }
    name != "" && /"packageCount"[[:space:]]*:/ { cnt = number($0, "packageCount") }
    name != "" && /"downloadUrl"[[:space:]]*:/ { url = quoted($0, "downloadUrl") }
    name != "" && /"packages"[[:space:]]*:/ { inp = 1; next }
    name != "" && inp {
      if ($0 ~ /\]/) { inp = 0; next }
      p = quoted($0, "")
      if (p != "") { if (pkgs == "") pkgs = p; else pkgs = pkgs "|" p }
    }
    END { emit() }
  ' "$_M" | sort -n
}

gapps_nik_fetch() {
  _V="$1"
  _A="$2"
  _SEL="$3"
  mkdir -p "$ROOT" 2>/dev/null || return 1
  if [ -n "$_SEL" ]; then
    _CANDIDATES=$(gapps_nik_releases "$_V" | grep -Fx "$_SEL" | head -1)
    [ -n "$_CANDIDATES" ] || return 1
  else
    _CANDIDATES=$(gapps_nik_releases "$_V" | head -3) || return 1
    [ -n "$_CANDIDATES" ] || return 1
  fi
  fetch_progress "$GAPPS_FETCH_STATE" 40 "folder"
  for _C in $_CANDIDATES; do
    _MAN=$(gapps_nik_manifest_for_folder "$_V" "$_C") || continue
    [ -s "$_MAN" ] || continue
    GAPPS_REL_FOLDER=$_C
    fetch_progress "$GAPPS_FETCH_STATE" 65 "manifest"
    _RID=$(sed -n 's/.*"registryReleaseId"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_MAN" | head -1)
    [ -n "$_RID" ] || _RID=$(sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_MAN" | head -1)
    _RDATE=$(sed -n 's/.*"releaseDate"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_MAN" | head -1)
    _RCONF=$(sed -n 's/.*"configVersion"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_MAN" | head -1)
    GAPPS_REL_DATE=${_RDATE:-unknown}
    GAPPS_REL_VERSION=${_RCONF:--}
    GAPPS_REL_TAG=${_RID:-$_C}
    gapps_nik_parse "$_MAN" "$_A"
    return $?
  done
  return 1
}

gapps_fetch() {
  _VENDOR="$1"
  _V="$2"
  _A="$3"
  _SEL="$4"
  [ -n "$_VENDOR" ] || _VENDOR=mindthegapps
  [ -n "$_V" ] || _V=$(gapps_android) || return 1
  [ -n "$_A" ] || _A=$(gapps_arch)
  mkdir -p "$ROOT" 2>/dev/null || return 1
  GAPPS_REL_DATE=unknown
  GAPPS_REL_VERSION=-
  GAPPS_REL_TAG=-
  GAPPS_REL_FOLDER=
  rm -f "$GAPPS_VARIANTS.tmp" 2>/dev/null
  fetch_progress "$GAPPS_FETCH_STATE" 5 "starting"
  case "$_VENDOR" in
    mindthegapps)
      fetch_progress "$GAPPS_FETCH_STATE" 15 "mindthegapps"
      gapps_mind_fetch "$_V" "$_A" "$_SEL" > "$GAPPS_VARIANTS.tmp" || return 1 ;;
    nikgapps)
      fetch_progress "$GAPPS_FETCH_STATE" 15 "nikgapps"
      gapps_nik_fetch "$_V" "$_A" "$_SEL" > "$GAPPS_VARIANTS.tmp" || return 1 ;;
    *) return 1 ;;
  esac
  fetch_progress "$GAPPS_FETCH_STATE" 80 "parsing"
  [ -s "$GAPPS_VARIANTS.tmp" ] || { rm -f "$GAPPS_VARIANTS.tmp"; return 1; }
  mv -f "$GAPPS_VARIANTS.tmp" "$GAPPS_VARIANTS" || return 1
  fetch_progress "$GAPPS_FETCH_STATE" 92 "finalize"
  printf '%s|%s|%s|%s\n' "$_VENDOR" "$_V" "$_A" "${_SEL:-$GAPPS_REL_FOLDER}" > "$GAPPS_KEY.tmp" &&
    mv -f "$GAPPS_KEY.tmp" "$GAPPS_KEY" || return 1
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$_VENDOR" "$_V" "$_A" "$(gapps_device 2>/dev/null || printf unknown)" \
    "$GAPPS_REL_DATE" "$GAPPS_REL_VERSION" "$GAPPS_REL_TAG" \
    "${GAPPS_REL_FOLDER:--}" > "$GAPPS_META.tmp" &&
    mv -f "$GAPPS_META.tmp" "$GAPPS_META"
  fetch_progress "$GAPPS_FETCH_STATE" 98 "done"
}

gapps_cache_ok() {
  [ -s "$GAPPS_VARIANTS" ] || return 1
  awk -F'\t' '
    NF != 9 { bad = 1 }
    { for (i = 1; i <= NF; i++) if ($i == "") bad = 1 }
    END { exit bad ? 1 : 0 }
  ' "$GAPPS_VARIANTS"
}

gapps_ensure() {
  _VENDOR="$1"
  _V="$2"
  _A="$3"
  _SEL="$4"
  [ -n "$_VENDOR" ] || _VENDOR=mindthegapps
  [ -n "$_V" ] || _V=$(gapps_android) || return 1
  [ -n "$_A" ] || _A=$(gapps_arch)
  _CURKEY=$(cat "$GAPPS_KEY" 2>/dev/null)
  _MATCH=0
  if [ "$_CURKEY" = "$_VENDOR|$_V|$_A|${_SEL:-}" ]; then
    _MATCH=1
  elif [ -z "$_SEL" ] && [ "$_VENDOR" = nikgapps ]; then
    case "$_CURKEY" in
      "$_VENDOR|$_V|$_A|"*) _MATCH=1 ;;
    esac
  fi
  if [ "$_MATCH" -ne 1 ] || ! gapps_cache_ok || [ ! -s "$GAPPS_META" ]; then
    gapps_fetch "$_VENDOR" "$_V" "$_A" "$_SEL" || return 1
  fi
  # Synchronous in-action ensure (list/download/verify) must publish the final
  # state so the WebUI never sees a stale running record with a dead PID.
  printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
}

gapps_json() {
  awk -F'\t' '
    function esc(s) {
      gsub(/\\/, "\\\\", s)
      gsub(/"/, "\\\"", s)
      return s
    }
    NR == FNR {
      if (NR == 1) {
        mv = ($1 == "nikgapps") ? "NikGapps" : "MindTheGapps"
        printf "{\n"
        printf "  \"vendor\": \"%s\",\n", esc(mv)
        printf "  \"version\": \"%s\",\n", esc($2)
        printf "  \"arch\": \"%s\",\n", esc($3)
        printf "  \"device\": \"%s\",\n", esc($4)
        printf "  \"releaseDate\": \"%s\",\n", esc($5)
        printf "  \"releaseVersion\": \"%s\",\n", esc($6)
        printf "  \"releaseTag\": \"%s\",\n", esc($7)
        printf "  \"releaseFolder\": \"%s\",\n", esc($8 != "" ? $8 : "-")
        printf "  \"variants\": [\n"
        first = 1
      }
      next
    }
    $4 != "" {
      sha = ($5 == "-") ? "" : $5
      pkgs = ($9 == "-") ? "" : $9
      pj = ""
      if (pkgs != "") {
        n = split(pkgs, arr, "|")
        for (i = 1; i <= n; i++) {
          if (arr[i] == "") continue
          if (pj != "") pj = pj ","
          pj = pj "\"" esc(arr[i]) "\""
        }
      }
      if (!first) printf ",\n"
      printf "    {\"id\": \"%s\", \"label\": \"%s\", \"filename\": \"%s\", \"sha256\": \"%s\", \"size\": %s, \"url\": \"%s\", \"count\": %s, \"packages\": [%s]}",
        esc($2), esc($3), esc($4), esc(sha), ($6 != "" ? $6 : "0"), esc($7), ($8 != "" ? $8 : "0"), pj
      first = 0
    }
    END {
      printf "\n  ]\n}\n"
    }
  ' "$GAPPS_META" "$GAPPS_VARIANTS"
}

gapps_count() {
  [ -f "$GAPPS_VARIANTS" ] || return 1
  wc -l < "$GAPPS_VARIANTS" | tr -d ' '
}

gapps_busy() {
  [ -f "$GAPPS_STATE" ] || return 1
  grep -q '^STATE=running' "$GAPPS_STATE" || return 1
  [ -f "$GAPPS_PARTS/worker.pid" ] || return 1
  kill -0 "$(cat "$GAPPS_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
}

gapps_status_out() {
  ota_state_out "$GAPPS_STATE" gapps_busy
}

gapps_worker() {
  OTA_STATE="$GAPPS_STATE" OTA_PARTS="$GAPPS_PARTS" ota_worker "$@"
}

gapps_fetch_worker() {
  _VENDOR="$1"
  _V="$2"
  _A="$3"
  _SEL="$4"
  mkdir -p "$DIR" 2>/dev/null || return 1
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null
  mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
  if gapps_fetch "$_VENDOR" "$_V" "$_A" "$_SEL"; then
    printf 'STATE=done PCT=100 DETAIL=ok PID=%s\n' "$$" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null \
      && mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
  else
    printf 'STATE=failed PCT=0 DETAIL=GAPPS_FETCH_FAILED PID=%s\n' "$$" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null \
      && mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
  fi
}

gapps_verify() {
  _E="$1"
  _DEST="$2"
  case "$_E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
  _LINE=$(sed -n "${_E}p" "$GAPPS_VARIANTS" 2>/dev/null)
  # Split on tabs without globbing: URLs contain ? and [ which pathname
  # expansion would otherwise mangle.
  _OLDIFS=$IFS
  IFS="$(printf '\t')"
  case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
  set -- $_LINE
  [ "$_NOGLOB" = on ] || set +f
  IFS=$_OLDIFS
  _F="${4:-}"
  _H="${5:-}"
  [ "$_H" = "-" ] && _H=
  _Z="${6:-}"
  [ -n "$_F" ] && [ -n "$_Z" ] || ota_fail "GAPPS_BAD_ENTRY"
  _F=$(ota_safe "${_F##*/}")
  _P="$_DEST/$_F"
  [ -f "$_P" ] || ota_fail "VERIFY_MISSING"
  _S=$(stat -c %s "$_P" 2>/dev/null)
  [ "$_S" = "$_Z" ] || ota_fail "SIZE_MISMATCH"
  _G=$(hash_file "$_P")
  if [ -n "$_H" ]; then
    [ "$_G" = "$_H" ] || ota_fail "HASH_MISMATCH"
    say "OK_VERIFY NAME=$_F SIZE=$_S SHA256=$_G FILE=$_P"
    return 0
  fi
  if [ -f "$_P.sha256" ]; then
    _KNOWN=$(awk 'NR == 1 { print $1 }' "$_P.sha256" 2>/dev/null)
    [ -n "$_KNOWN" ] && [ "$_KNOWN" != "$_G" ] && ota_fail "HASH_MISMATCH"
  fi
  printf '%s  %s\n' "$_G" "$_F" > "$_P.sha256" 2>/dev/null
  say "OK_VERIFY_SIZE NAME=$_F SIZE=$_S SHA256=$_G FILE=$_P"
}

recovery_identify() {
  _F=$1
  _K=Unknown
  magic_ok "$_F" || { printf '%s' "$_K"; return 1; }

  _SIG=$(stat -c '%s:%Y' "$_F" 2>/dev/null)
  _CACHE="$ROOT/.rec-id-cache"
  if [ -n "$_SIG" ] && [ -f "$_CACHE" ]; then
    _HIT=$(awk -F'\t' -v f="$_F" -v s="$_SIG" '$1 == f && $2 == s { print $3; exit }' "$_CACHE" 2>/dev/null)
    if [ -n "$_HIT" ]; then
      printf '%s' "$_HIT"
      return 0
    fi
  fi

  # A patched boot image (APatch/Magisk/KernelSU) carries a root signature and
  # is never a recovery, even when it happens to contain "twrp"/"orangefox"
  # strings. The signature check runs before any recovery marker scan. Fixed
  # strings are used because a regex grep over a 100 MiB image takes had 17 s
  # on device (toybox), while fixed strings take about 0.3 s.
  if grep -aF -e KernelPatch -e Magisk -e KernelSU "$_F" >/dev/null 2>&1; then
    _K=Boot
  fi

  if [ "$_K" = Unknown ]; then
    _MB=
    if command -v magiskboot >/dev/null 2>&1; then _MB=$(command -v magiskboot); else
      for _C in /data/adb/magisk/magiskboot /data/adb/ap/bin/magiskboot /data/adb/ksu/bin/magiskboot /data/adb/ksud/magiskboot; do
        [ -x "$_C" ] && { _MB=$_C; break; }
      done
    fi

    if [ -n "$_MB" ]; then
      _TMP=/data/adb/rdes/.recovery-inspect.$$
      mkdir -p "$_TMP/root" 2>/dev/null || _TMP=
      if [ -n "$_TMP" ]; then
        (cd "$_TMP" && "$_MB" unpack "$_F" >/dev/null 2>&1) || :
        for _R in "$_TMP"/ramdisk.cpio "$_TMP"/ramdisk.cpio.*; do
          [ -f "$_R" ] || continue
          LC_ALL=C grep -aqiF -e 'orangefox' -e 'fox_' "$_R" 2>/dev/null && { _K=OrangeFox; break; }
          LC_ALL=C grep -aqiF 'twrp' "$_R" 2>/dev/null && { _K=TWRP; break; }
          if command -v cpio >/dev/null 2>&1; then
            (cd "$_TMP/root" && cpio -idu < "$_R" >/dev/null 2>&1) || :
          fi
        done
        if [ "$_K" = Unknown ] && [ -d "$_TMP/root" ]; then
          if grep -rIqi 'orangefox\|fox_' "$_TMP/root" 2>/dev/null; then
            _K=OrangeFox
          elif grep -rIqi 'twrp' "$_TMP/root" 2>/dev/null; then
            _K=TWRP
          elif grep -rIqi 'androidboot\.recovery\|/system/bin/recovery' "$_TMP/root" 2>/dev/null; then
            _K=StockRecovery
          fi
        fi
        rm -rf "$_TMP" 2>/dev/null
      fi
    fi

    # A custom build is usually named after the project. Use that hint when
    # the content scan could not find a signature, e.g. a compressed ramdisk
    # that magiskboot cannot unpack without root.
    if [ "$_K" = Unknown ]; then
      _BL=$(printf '%s' "${_F##*/}" | tr 'A-Z' 'a-z')
      case "$_BL" in
        *orangefox*) _K=OrangeFox ;;
        *twrp*) _K=TWRP ;;
        *recovery*) _K=StockRecovery ;;
      esac
    fi

    # No whole-image "recovery" string search: a boot image frequently contains
    # that string, which would misclassify it as StockRecovery. Stock recoveries
    # stay covered by their file names (recovery_a.img / recovery_b.img / a
    # name containing "recovery"), which recovery_name_ok accepts.
  fi

  # A valid Android image without any recovery signature is a boot image or
  # kernel. It is still recognizable, but must never be offered as a recovery
  # candidate (the content gate in recovery_candidate_ok accepts only
  # OrangeFox/TWRP).
  [ "$_K" = Unknown ] && _K=Boot

  if [ -n "$_SIG" ] && mkdir -p "$ROOT" 2>/dev/null; then
    {
      [ -f "$_CACHE" ] && awk -F'\t' -v f="$_F" '$1 != f' "$_CACHE" 2>/dev/null
      printf '%s\t%s\t%s\n' "$_F" "$_SIG" "$_K"
    } > "$_CACHE.tmp" 2>/dev/null && mv -f "$_CACHE.tmp" "$_CACHE" 2>/dev/null || rm -f "$_CACHE.tmp" 2>/dev/null
  fi
  printf '%s' "$_K"
}

# Read-only check of the active recovery ramdisk. HOOK=yes in the general
# status only says the generated restore script exists under /data; this check
# confirms OrangeFox's active-slot runatboot/postrecovery hooks actually call it.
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

  # Optional argument: the active slot already resolved by the caller.
  _S=${1:-$(slot)}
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
    _SRC=$(find /data/app -maxdepth 5 -name libmagiskboot.so 2>/dev/null | head -1)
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
  # Unpack straight from the block device when magiskboot supports it: this
  # avoids writing a full 64-100 MB recovery copy to /data just to inspect it.
  # Fall back to the copy path for magiskboot builds that cannot read nodes.
  _UNPACKED=no
  if magic_ok "$_P" && (cd "$_T" && "$_MB" unpack -h "$_P" >/dev/null 2>&1); then
    _UNPACKED=yes
  else
    rm -rf "$_T" 2>/dev/null
    mkdir -p "$_T" 2>/dev/null || { printf 'unknown'; return; }
    if dd if="$_P" of="$_T/recovery.img" bs=4M 2>/dev/null \
        && magic_ok "$_T/recovery.img" \
        && (cd "$_T" && "$_MB" unpack -h recovery.img >/dev/null 2>&1); then
      _UNPACKED=yes
    fi
  fi
  if [ "$_UNPACKED" != yes ]; then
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
    [ "$_EARLY" = yes ] && [ "$_POST" = yes ] && break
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

# Combined pre-flash readiness check for one image and one target partition.
# Prints a single KEY=value line: OK, REASON, MAGIC, SLOT_MATCH, DEV,
# PENDING, TARGET. Read-only; nothing is flashed or written.
preflash_check() {
  _TF=$1
  _IMG=$2
  case "$_IMG" in
    off) _IMG=$(off_image) ;;
    on) _IMG=$(on_image) ;;
  esac
  _OK=no
  _REASON=invalid-target
  _MAGIC=no
  _SMATCH=no
  _DEV=no
  _PEND=no
  _TGT=none
  case "$_TF" in
    boot-active)
      _S=$(slot); _S=${_S#_}
      if [ "$_S" = a ] || [ "$_S" = b ]; then
        _TGT=/dev/block/by-name/boot_$_S
        _SMATCH=yes
      fi
      ;;
    recovery-active)
      _S=$(slot); _S=${_S#_}
      if [ -n "$_S" ]; then
        _TGT=/dev/block/by-name/recovery_$_S
        _SMATCH=yes
      fi
      ;;
    sysupd-recovery|sysupd-boot)
      _S=$(inactive_slot) || _S=
      if [ -n "$_S" ]; then
        if [ "$_TF" = sysupd-recovery ]; then
          _TGT=/dev/block/by-name/recovery_$_S
        else
          _TGT=/dev/block/by-name/boot_$_S
        fi
        _SMATCH=yes
      fi
      ;;
    recovery-both)
      # Slot backups are first-copy stock images and are valid for both slots;
      # other accepted candidates (OrangeFox/TWRP content) also match both.
      case "${_IMG##*/}" in
        recovery_a.img|recovery_b.img) _SMATCH=yes ;;
        *)
          _ET=$(recovery_identify "$_IMG" 2>/dev/null) || _ET=Unknown
          case "$_ET" in
            OrangeFox|TWRP) _SMATCH=yes ;;
            *) _SMATCH=no ;;
          esac
          ;;
      esac
      if [ "$_SMATCH" = yes ]; then
        _TGT=/dev/block/by-name/recovery_a,/dev/block/by-name/recovery_b
      fi
      ;;
  esac
  if [ "$_SMATCH" = yes ] && [ -n "$_IMG" ] && [ -f "$_IMG" ]; then
    magic_ok "$_IMG" && _MAGIC=yes
  fi
  if [ -n "$_TGT" ]; then
    _ALLDEV=yes
    case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
    for _D in $(printf '%s' "$_TGT" | tr ',' ' '); do
      [ -e "$_D" ] || _ALLDEV=no
    done
    [ "$_NOGLOB" = on ] || set +f
    [ "$_ALLDEV" = yes ] && _DEV=yes
  fi
  [ -f /data/unencrypted/rdes-pending ] && _PEND=yes
  if [ "$_MAGIC" = yes ] && [ "$_SMATCH" = yes ] && [ "$_DEV" = yes ]; then
    _OK=yes
    _REASON=ok
  elif [ "$_SMATCH" = no ]; then
    _REASON=slot
  elif [ "$_MAGIC" = no ]; then
    _REASON=magic
  else
    _REASON=device
  fi
  if [ "$_OK" = yes ]; then
    timeline_log preflash ok target=$_TF img=$_IMG
  else
    timeline_log preflash fail target=$_TF reason=$_REASON
  fi
  say "OK=$_OK REASON=$_REASON MAGIC=$_MAGIC SLOT_MATCH=$_SMATCH DEV=$_DEV PENDING=$_PEND TARGET=$_TGT IMG=$_IMG"
}

# ---- System Diff: hash-based snapshots of boot and recovery partitions. ----
# Snapshots are stored as one file per capture under $ROOT/snap and contain
# SLOT, BOOT_STATE, BOOT_SHA, RECOVERY_A_SHA and RECOVERY_B_SHA. The compare
# action reads the newest snapshot and reports which components changed.
sysdiff_current() {
  _S=$(slot); _S=${_S#_}; [ -n "$_S" ] || _S=unknown
  _B=
  if [ "$_S" = a ] || [ "$_S" = b ]; then
    _B=/dev/block/by-name/boot_$_S
  fi
  _ST=unknown; _SH=none
  if [ -n "$_B" ]; then
    if boot_is_patched "$_B"; then _ST=patched; else _ST=unpatched; fi
    command -v sha256sum >/dev/null 2>&1 && _SH=$(hash_file "$_B")
  fi
  _RA=none; _RB=none
  if command -v sha256sum >/dev/null 2>&1; then
    [ -e /dev/block/by-name/recovery_a ] && _RA=$(hash_file /dev/block/by-name/recovery_a)
    [ -e /dev/block/by-name/recovery_b ] && _RB=$(hash_file /dev/block/by-name/recovery_b)
  fi
  printf 'SLOT=%s BOOT_STATE=%s BOOT_SHA=%s RECOVERY_A_SHA=%s RECOVERY_B_SHA=%s\n' \
    "$_S" "$_ST" "$_SH" "$_RA" "$_RB"
}

sysdiff_capture() {
  mkdir -p "$ROOT/snap" 2>/dev/null || { say "ERROR: SNAPSHOT_DIR"; exit 1; }
  _TS=$(date '+%s' 2>/dev/null) || _TS=0
  # Two captures in the same second would overwrite each other; bump the
  # timestamp until the name is free.
  _F="$ROOT/snap/snap-$_TS"
  while [ -e "$_F" ]; do _TS=$((_TS + 1)); _F="$ROOT/snap/snap-$_TS"; done
  sysdiff_current > "$_F" 2>/dev/null
  timeline_log diff snapshot saved file=$(basename "$_F")
  say "OK_SNAP:$(basename "$_F")"
}

sysdiff_compare() {
  _NEWEST=$(ls -1 "$ROOT/snap" 2>/dev/null | tail -n 1)
  if [ -z "$_NEWEST" ]; then
    say "DIFF=none"
    return
  fi
  _OLD="$ROOT/snap/$_NEWEST"
  _CUR=$(sysdiff_current)
  _OS=$(printf '%s\n' "$_CUR" | awk '{print $1}' | cut -d= -f2)
  _OST=$(printf '%s\n' "$_CUR" | awk '{print $2}' | cut -d= -f2)
  _OSH=$(printf '%s\n' "$_CUR" | awk '{print $3}' | cut -d= -f2)
  _ORA=$(printf '%s\n' "$_CUR" | awk '{print $4}' | cut -d= -f2)
  _ORB=$(printf '%s\n' "$_CUR" | awk '{print $5}' | cut -d= -f2)
  _PS=$(sed -n 's/.*SLOT=\([^ ]*\).*/\1/p' "$_OLD" 2>/dev/null)
  _PST=$(sed -n 's/.*BOOT_STATE=\([^ ]*\).*/\1/p' "$_OLD" 2>/dev/null)
  _PSH=$(sed -n 's/.*BOOT_SHA=\([^ ]*\).*/\1/p' "$_OLD" 2>/dev/null)
  _PRA=$(sed -n 's/.*RECOVERY_A_SHA=\([^ ]*\).*/\1/p' "$_OLD" 2>/dev/null)
  _PRB=$(sed -n 's/.*RECOVERY_B_SHA=\([^ ]*\).*/\1/p' "$_OLD" 2>/dev/null)
  _CH=""
  [ "$_OS" != "$_PS" ] && _CH=slot
  if [ "$_OST" != "$_PST" ] || \
     { [ "$_OSH" != none ] && [ "$_PSH" != none ] && [ "$_OSH" != "$_PSH" ]; }; then
    [ -n "$_CH" ] && _CH="$_CH|boot" || _CH=boot
  fi
  if [ "$_ORA" != none ] && [ "$_PRA" != none ] && [ "$_ORA" != "$_PRA" ]; then
    [ -n "$_CH" ] && _CH="$_CH|recovery_a" || _CH=recovery_a
  fi
  if [ "$_ORB" != none ] && [ "$_PRB" != none ] && [ "$_ORB" != "$_PRB" ]; then
    [ -n "$_CH" ] && _CH="$_CH|recovery_b" || _CH=recovery_b
  fi
  if [ -n "$_CH" ]; then
    _SIG="${_OS}:${_CH}"
    _LAST=""
    [ -f "$ROOT/.snap-last" ] && _LAST=$(cat "$ROOT/.snap-last" 2>/dev/null)
    if [ "$_SIG" != "$_LAST" ]; then
      printf '%s\n' "$_SIG" > "$ROOT/.snap-last" 2>/dev/null
      timeline_log diff changed "$_CH" slot=$_OS
    fi
    say "DIFF=yes CHANGED=$_CH SLOT_CHANGED=$([ "$_OS" != "$_PS" ] && echo yes || echo no) BEFORE=$_NEWEST CURRENT_SLOT=$_OS"
  else
    say "DIFF=no CHANGED=none SLOT_CHANGED=no BEFORE=$_NEWEST CURRENT_SLOT=$_OS"
  fi
}

# ---- Backup Manager: read-only inventory of all backup artifacts. ----
# Entries are deduplicated by device:inode, so the same physical file under
# $DIR and $MDIR is listed once. Output: COUNT plus base64 lines of
# kind|path|size|date.
sysdiff_clean() {
  _KEEP=${1:-5}
  case "$_KEEP" in ''|*[!0-9]*) _KEEP=5 ;; esac
  _ALL=$(ls -1 "$ROOT/snap" 2>/dev/null)
  _N=0
  for _s in $_ALL; do _N=$((_N+1)); done
  _RM=0
  if [ "$_N" -gt "$_KEEP" ]; then
    _CUT=$((_N - _KEEP))
    _N=0
    for _s in $_ALL; do
      _N=$((_N+1))
      if [ "$_N" -le "$_CUT" ]; then
        rm -f "$ROOT/snap/$_s" 2>/dev/null && _RM=$((_RM+1))
      fi
    done
  fi
  say "CLEANED=$_RM KEPT=$_KEEP"
}

backup_clear() {
  # Delete backup artifacts listed by backup_inventory. Never delete the
  # packaged module asset. Staged restore files are kept while a restore is
  # pending so a scheduled restore cannot break.
  rm -f "$DIR/recovery_a.img" "$DIR/recovery_b.img" \
        "$MDIR/recovery_a.img" "$MDIR/recovery_b.img" \
        "$ROOT/images/boot-on.img" "$ROOT/images/boot-off.img" \
        "$DIR/root-on.zip" "$MDIR/root-on.zip" 2>/dev/null
  if [ ! -f /data/unencrypted/rdes-pending ] && [ ! -s /cache/recovery/openrecoveryscript ]; then
    rm -f /data/unencrypted/rdes-on.img /data/cache/rdes-on.img \
          /data/unencrypted/rdes-restore.sh 2>/dev/null
  fi
  if [ -d "$ROOT/keybox" ]; then
    rm -rf "$ROOT/keybox" 2>/dev/null
  fi
  if [ -d /data/adb/rdes-backups ]; then
    rm -rf /data/adb/rdes-backups/rdes.bak.* 2>/dev/null
  fi
  say "OK_BACKUP_CLEARED"
}

backup_inventory() {
  _F="$ROOT/.inv.tmp.$$"
  : > "$_F" 2>/dev/null
  mkdir -p "$ROOT/.cache" 2>/dev/null
  _seen=""
  _addinv() {
    # One stat call per file instead of three: shape is dev:ino|size|date.
    _st=$(stat -c '%d:%i|%s|%y' "$2" 2>/dev/null)
    case "$_st" in *'|'*) ;; *) return ;; esac
    _di=${_st%%|*}; _rest=${_st#*|}
    _sz=${_rest%%|*}; _mt=${_rest#*|}; _mt=${_mt%% *}
    case " $_seen " in *" $_di "*) return ;; esac
    _seen=" $_seen $_di"
    printf '%s|%s|%s|%s|%s\n' "$1" "$2" "$_sz" "$_mt" "${5:-}" >> "$_F" 2>/dev/null
  }
  _rec_type() {
    case "$1" in
      OrangeFox) printf 'orangefox' ;;
      TWRP) printf 'twrp' ;;
      StockRecovery) if lineageos_detected; then printf 'lineageos(stock)'; else printf 'stock'; fi ;;
      Boot) printf 'boot' ;;
      *) printf 'unknown' ;;
    esac
  }
  boot_kind() {
    _F=$1
    [ -f "$_F" ] || { printf 'unknown'; return; }
    if grep -a -qF 'KernelPatch' "$_F" 2>/dev/null; then printf 'apatch'; return; fi
    if grep -a -qF 'Magisk' "$_F" 2>/dev/null; then printf 'magisk'; return; fi
    if grep -a -qF 'KernelSU' "$_F" 2>/dev/null; then printf 'kernelsu'; return; fi
    printf 'stock'
  }
  boot_kernel() {
    _F=$1
    [ -f "$_F" ] || return 0
    _KV=$(grep -a -o 'Linux version [0-9][A-Za-z0-9._-]*' "$_F" 2>/dev/null | head -1)
    [ -n "$_KV" ] && printf '%s' "${_KV#Linux version }"
  }
  # Boot-image identification is expensive (whole-file greps). Cache the kind
  # and kernel string per file identity (size:mtime), like the recovery and
  # SHA caches, so repeated backup inventories stay fast.
  _boot_ident() {
    _BF=$1
    [ -f "$_BF" ] || { printf 'unknown|'; return; }
    _BID=$(stat -c '%s:%Y' "$_BF" 2>/dev/null)
    _BK=$(awk -F '|' -v f="$_BF" -v id="$_BID" '$1==f && $2==id {print $3 "|" $4; exit}' "$ROOT/.cache/inv-boot" 2>/dev/null)
    [ -n "$_BK" ] && { printf '%s' "$_BK"; return; }
    _K=$(boot_kernel "$_BF")
    _T=$(boot_kind "$_BF")
    # Rewrite the cache atomically with the new line (dedup by path), like
    # .sha-cache, so parallel inventories cannot interleave or grow unbounded.
    if mkdir -p "$ROOT/.cache" 2>/dev/null; then
      {
        [ -f "$ROOT/.cache/inv-boot" ] && awk -F '|' -v f="$_BF" '$1 != f' "$ROOT/.cache/inv-boot" 2>/dev/null
        printf '%s|%s|%s|%s\n' "$_BF" "$_BID" "$_T" "$_K"
      } > "$ROOT/.cache/inv-boot.tmp" 2>/dev/null \
        && mv -f "$ROOT/.cache/inv-boot.tmp" "$ROOT/.cache/inv-boot" 2>/dev/null \
        || rm -f "$ROOT/.cache/inv-boot.tmp" 2>/dev/null
    fi
    printf '%s|%s' "$_T" "$_K"
  }
  _bs() {
    _BI=$(_boot_ident "$1")
    _T=${_BI%%|*}; _K=${_BI#*|}
    if [ -n "$_K" ]; then printf '%s / %s' "$_K" "$_T"; else printf '%s' "$_T"; fi
  }
  _invrec() { _addinv recovery-backup "$1" "" "" "$(_rec_type "$(recovery_identify "$1")")"; }
  [ -f "$DIR/recovery_a.img" ] && _invrec "$DIR/recovery_a.img"
  [ -f "$DIR/recovery_b.img" ] && _invrec "$DIR/recovery_b.img"
  [ -f "$MDIR/recovery_a.img" ] && _invrec "$MDIR/recovery_a.img"
  [ -f "$MDIR/recovery_b.img" ] && _invrec "$MDIR/recovery_b.img"
  [ -f "$ROOT/images/boot-on.img" ] && _addinv boot-backup "$ROOT/images/boot-on.img" "" "" "$(_bs "$ROOT/images/boot-on.img")"
  [ -f "$ROOT/images/boot-off.img" ] && _addinv boot-backup "$ROOT/images/boot-off.img" "" "" "$(_bs "$ROOT/images/boot-off.img")"
  [ -f "$ASSETS/root-on.zip" ] && _addinv root-on-zip "$ASSETS/root-on.zip"
  [ -f "$DIR/root-on.zip" ] && _addinv root-on-zip "$DIR/root-on.zip"
  [ -f "$MDIR/root-on.zip" ] && _addinv root-on-zip "$MDIR/root-on.zip"
  [ -f /data/unencrypted/rdes-on.img ] && _addinv staged-restore /data/unencrypted/rdes-on.img
  [ -f /data/cache/rdes-on.img ] && _addinv staged-restore /data/cache/rdes-on.img
  [ -f /data/unencrypted/rdes-restore.sh ] && _addinv restore-script /data/unencrypted/rdes-restore.sh
  if [ -d "$ROOT/keybox" ]; then
    for _f in "$ROOT/keybox"/*; do
      [ -f "$_f" ] && _addinv keybox-state "$_f"
    done
  fi
  if [ -d /data/adb/rdes-backups ]; then
    for _d in /data/adb/rdes-backups/rdes.bak.*; do
      [ -d "$_d" ] || continue
      _mt=$(stat -c %y "$_d/README.md" 2>/dev/null | cut -d' ' -f1)
      case "$_mt" in ''|*[!0-9]*) _mt=$(stat -c %y "$_d" 2>/dev/null | cut -d' ' -f1) ;; esac
      printf 'module-backup|%s|0|%s
' "$_d" "$_mt" >> "$_F" 2>/dev/null
    done
  fi
  _N=$(wc -l < "$_F" 2>/dev/null); case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
  _JSON='{"count":'$_N',"list":['
  _SEP=""
  while IFS='|' read -r _a _b _c _d _e; do
    [ -n "$_a" ] || continue
    _JSON="${_JSON}${_SEP}{\"kind\":\"$(_jsonesc "$_a")\",\"path\":\"$(_jsonesc "$_b")\",\"size\":\"$(_jsonesc "$_c")\",\"date\":\"$(_jsonesc "$_d")\",\"type\":\"$(_jsonesc "$_e")\"}"
    _SEP=","
  done < "$_F"
  _JSON="$_JSON]}"
  rm -f "$_F" 2>/dev/null
  say_json "$_JSON"
}

# --- ZAMR repository (zelect0r.github.io/zamr): module index + installer -------
ZAMR_LINES="$ROOT/zamr-lines"
ZAMR_VERSIONS="$ROOT/zamr-versions"

zamr_fail() {
  printf 'ERROR=%s\n' "$1"
  exit 1
}

zamr_clean() {
  # Delete all ZAMR caches: module index, version index and GitHub release API
  # caches, so the next Load Modules / version list is fetched fresh.
  rm -f "$ZAMR_LINES" "$ZAMR_VERSIONS" "$ROOT/zamr.json.tmp" 2>/dev/null
  rm -f "$ROOT"/.zamr-gh-* 2>/dev/null
  rm -f "$ROOT/.cache/zamr.list" "$ROOT/.cache/zamr.upd" "$ROOT"/.cache/zamr.v.* 2>/dev/null
  say "OK_ZAMR_CACHE_CLEARED"
}

zamr_update() {
  # Force a repository refresh: invalidate the GitHub release API caches and
  # refetch the module index from the ZAMR repository.
  rm -f "$ROOT"/.zamr-gh-* 2>/dev/null
  rm -f "$ROOT/.cache/zamr.list" "$ROOT/.cache/zamr.upd" "$ROOT"/.cache/zamr.v.* 2>/dev/null
  zamr_fetch
}

zamr_fetch() {
  mkdir -p "$ROOT" 2>/dev/null
  curl -fLsS --connect-timeout 15 --max-time 30 \
    "https://zelect0r.github.io/zamr/json/modules.json?v=$(date +%s)" \
    -o "$ROOT/zamr.json.tmp" 2>/dev/null || zamr_fail ZAMR_FETCH_FAILED
  [ -s "$ROOT/zamr.json.tmp" ] || zamr_fail ZAMR_FETCH_FAILED
  awk '
    BEGIN { FS="\""; N=0 }
    /^      "id": / {
      if (N) emit()
      N=1; id=$4; nm=""; vr=""; au=""; de=""; sz=""; ur=""
    }
    /^      "name": / { if (nm=="") nm=$4 }
    /^      "version": / { if (vr=="") vr=$4 }
    /^      "author": / { if (au=="") au=$4 }
    /^      "description": / { if (de=="") de=$4 }
    /^      "size": / { if (sz=="") sz=$4 }
    /^          "zipUrl": / { if (ur=="") ur=$4 }
    END { if (N) emit() }
    function emit() {
      if (id != "" && ur != "")
        printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", id, nm, vr, de, au, sz, ur
    }
  ' "$ROOT/zamr.json.tmp" > "$ZAMR_LINES.tmp" 2>/dev/null
  awk '
    BEGIN { FS="\""; N=0 }
    /^      "id": / { N=1; id=$4; lastv="" }
    /^          "version": / { lastv=$4 }
    /^          "zipUrl": / { if (N && lastv != "") printf "%s\t%s\t%s\n", id, lastv, $4 }
  ' "$ROOT/zamr.json.tmp" > "$ZAMR_VERSIONS.tmp" 2>/dev/null
  rm -f "$ROOT/zamr.json.tmp" 2>/dev/null
  [ -s "$ZAMR_LINES.tmp" ] || zamr_fail ZAMR_NO_MODULES
  mv -f "$ZAMR_LINES.tmp" "$ZAMR_LINES" 2>/dev/null || zamr_fail ZAMR_FETCH_FAILED
  mv -f "$ZAMR_VERSIONS.tmp" "$ZAMR_VERSIONS" 2>/dev/null
  _N=$(wc -l < "$ZAMR_LINES" 2>/dev/null); case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
  say "COUNT=$_N"
}

zamr_list() {
  if [ ! -f "$ZAMR_LINES" ]; then say_json '{"count":0,"list":[]}'; return; fi
  _OUT=$(tr -d '\001-\010\013-\037' < "$ZAMR_LINES" | awk '
    BEGIN { FS="\t"; sep=""; n=0 }
    {
      if ($1 == "") next
      id=$1; nm=$2; vr=$3; de=$4; au=$5; sz=$6; ur=$7
      gsub(/\\/, "\\\\", id); gsub(/"/, "\\\"", id)
      gsub(/\\/, "\\\\", nm); gsub(/"/, "\\\"", nm)
      gsub(/\\/, "\\\\", vr); gsub(/"/, "\\\"", vr)
      gsub(/\\/, "\\\\", de); gsub(/"/, "\\\"", de)
      gsub(/\\/, "\\\\", au); gsub(/"/, "\\\"", au)
      gsub(/\\/, "\\\\", sz); gsub(/"/, "\\\"", sz)
      gsub(/\\/, "\\\\", ur); gsub(/"/, "\\\"", ur)
      printf "%s{\"id\":\"%s\",\"name\":\"%s\",\"version\":\"%s\",\"desc\":\"%s\",\"author\":\"%s\",\"size\":\"%s\",\"url\":\"%s\"}", sep, id, nm, vr, de, au, sz, ur
      sep=","
      n++
    }
    END { printf "\t%d", n }
  ')
  _N=${_OUT##*	}
  _LIST=${_OUT%	*}
  _JSON='{"count":'$_N',"list":['$_LIST']}'
  cache_set zamr.list "$_JSON" 2>/dev/null
  say_json "$_JSON"
}

ZAMR_LOG="$ROOT/zamr-install.log"
ZAMR_STATE="$ROOT/.zamr-install-status"

zamr_state_out() {
  [ -f "$ZAMR_STATE" ] || { say "STATE=idle DETAIL=none"; return; }
  _ST=$(cat "$ZAMR_STATE" 2>/dev/null)
  case "$_ST" in
    STATE=running*)
      _PID=$(printf '%s' "$_ST" | sed -n 's/.*PID=\([0-9]*\).*/\1/p')
      if [ -n "$_PID" ] && kill -0 "$_PID" 2>/dev/null; then :; else
        _MT=$(stat -c %Y "$ZAMR_STATE" 2>/dev/null); case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
        _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
        [ $((_NOW - _MT)) -gt 20 ] && _ST="STATE=failed DETAIL=INTERRUPTED"
      fi
      ;;
  esac
  say "$_ST"
}

zamr_log() {
  if [ -s "$ZAMR_LOG" ]; then
    _B=$(tail -c 16384 "$ZAMR_LOG" 2>/dev/null | base64 -w0 2>/dev/null)
    say "LOG_B64=$_B"
  else
    say "LOG_B64="
  fi
}

_bin() {
  for _c in "$@"; do
    case "$_c" in
      */*) [ -x "$_c" ] && { printf '%s' "$_c"; return 0; } ;;
      *) command -v "$_c" >/dev/null 2>&1 && { printf '%s' "$_c"; return 0; } ;;
    esac
  done
  return 1
}

# Version compare: prints 1 when $1 is newer, -1 when older, 0 when equal.
_vercmp() {
  _a=$(printf '%s' "$1" | sed 's/^[Vv]//' | tr -cd '0-9.')
  _b=$(printf '%s' "$2" | sed 's/^[Vv]//' | tr -cd '0-9.')
  awk -v a="$_a" -v b="$_b" 'BEGIN{
    na=split(a,A,"."); nb=split(b,B,".");
    m=(na>nb?na:nb);
    for(i=1;i<=m;i++){ x=(i<=na)?A[i]+0:0; y=(i<=nb)?B[i]+0:0; if(x<y){ print -1; exit } if(x>y){ print 1; exit } }
    print 0
  }'
}

# Latest available version for a ZAMR index line: GitHub release API first,
# modules.json fallback. Uses the same .zamr-gh-<sha8> cache as zamr_vlist.
zamr_latest_ver() {
  _LINE="$1"
  _ID=$(printf '%s' "$_LINE" | cut -f1)
  _URL=$(printf '%s' "$_LINE" | cut -f7)
  _AV=$(printf '%s' "$_LINE" | cut -f3)
  _REPO=$(printf '%s' "$_URL" | sed -n 's#https://github.com/\([^/]*/[^/]*\)/.*#\1#p')
  [ -n "$_REPO" ] || { printf '%s' "$_AV"; return; }
  _CACHE="$ROOT/.zamr-gh-$(printf '%s' "$_REPO" | sha256sum 2>/dev/null | cut -c1-8)"
  _AGE=9999
  if [ -f "$_CACHE" ]; then
    _MT=$(stat -c %Y "$_CACHE" 2>/dev/null); case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
    _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
    _AGE=$((_NOW - _MT))
  fi
  if [ ! -s "$_CACHE" ] || [ "$_AGE" -lt 0 ] || [ "$_AGE" -gt 300 ]; then
    _TMP="$_CACHE.tmp.$$"
    curl -fsSL -H 'Accept: application/vnd.github+json' --connect-timeout 8 --max-time 15 \
      "https://api.github.com/repos/$_REPO/releases?per_page=100" > "$_TMP" 2>/dev/null
    if [ -s "$_TMP" ]; then
      _AWK="$ROOT/.zamr-gh.$$.awk"
      cat > "$_AWK" <<'EOF'
BEGIN { FS = "\"" }
/"tag_name":/ {
  tag = $4;
  skip = 0;
  if (tag ~ /[Dd][Ee][Bb][Uu][Gg]/) skip = 1;
}
/"draft":/ { if ($0 ~ /true/) skip = 1 }
/"prerelease":/ { if ($0 ~ /true/) skip = 1 }
/"browser_download_url":/ {
  if (!skip) {
    u = $4;
    if (u ~ /\.zip$/ && u !~ /[Dd][Ee][Bb][Uu][Gg]/)
      print mid "\t" tag "\t" u;
  }
}
EOF
      awk -v mid="$_ID" -f "$_AWK" "$_TMP" > "$_CACHE.tmp.$$" 2>/dev/null
      rm -f "$_AWK" 2>/dev/null
      mv -f "$_CACHE.tmp.$$" "$_CACHE" 2>/dev/null
    fi
    rm -f "$_TMP" 2>/dev/null
  fi
  if [ -s "$_CACHE" ]; then
    _GH=$(awk -v id="$_ID" -F '\t' '$1==id { print $2; exit }' "$_CACHE" 2>/dev/null)
    [ -n "$_GH" ] && _AV="$_GH"
  fi
  printf '%s' "$_AV"
}

zamr_run() {
  _LINE="$1"
  ID=$(printf '%s' "$_LINE" | cut -f1)
  NM=$(printf '%s' "$_LINE" | cut -f2)
  VR=$(printf '%s' "$_LINE" | cut -f3)
  URL=$(printf '%s' "$_LINE" | cut -f7)
  echo "Module: ${NM:-$ID} ${VR:+($VR)}"
  [ -n "$URL" ] || { echo "ERROR: invalid entry"; exit 1; }
  case "$URL" in https://github.com/*) ;; *) echo "ERROR: untrusted URL"; exit 1 ;; esac
  F="zamr-$(ota_safe "$ID")-$(ota_safe "$VR").zip"
  DEST="$DIR/$F"
  echo "Downloading $URL"
  # Expected size: catalog column 6 first, then HTTP Content-Length.
  _SZ=$(printf '%s' "$_LINE" | cut -f6)
  case "$_SZ" in ''|*[!0-9]*) _SZ=0 ;; esac
  if [ "$_SZ" -le 0 ]; then
    _SZ=$(curl -fLsS --connect-timeout 10 --max-time 15 --head "$URL" 2>/dev/null \
      | awk 'BEGIN{IGNORECASE=1} tolower($1)=="content-length:" { gsub(/[^0-9]/,"",$2); print $2 }' | tail -1)
    case "$_SZ" in ''|*[!0-9]*) _SZ=0 ;; esac
  fi
  rm -f "$DEST" 2>/dev/null
  curl -fLsS --connect-timeout 15 --max-time 300 -o "$DEST" "$URL" \
    >/dev/null 2>&1 &
  _CPID=$!
  _LAST=0
  while kill -0 "$_CPID" 2>/dev/null; do
    _GOT=$(stat -c %s "$DEST" 2>/dev/null); case "$_GOT" in ''|*[!0-9]*) _GOT=0 ;; esac
    if [ "$_GOT" -ne "$_LAST" ]; then
      if [ "$_SZ" -gt 0 ]; then
        _PCT=$(awk -v g="$_GOT" -v z="$_SZ" 'BEGIN{p=(z>0)?g*100/z:0; if(p>100)p=100; printf "%d",p}')
      else
        _PCT=0
      fi
      printf 'STATE=running PID=%s PCT=%s GOT=%s TOTAL=%s NAME=%s DETAIL=downloading\n' \
        "$_CPID" "$_PCT" "$_GOT" "$_SZ" "$F" > "$ZAMR_STATE.tmp" 2>/dev/null
      mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
      _LAST=$_GOT
    fi
    sleep 1
  done
  wait "$_CPID" || { echo "ERROR: download failed"; rm -f "$DEST"; exit 1; }
  echo "Downloaded $(stat -c %s "$DEST" 2>/dev/null) bytes -> $DEST"
  unzip -l "$DEST" 2>/dev/null | awk '{print $NF}' | grep -qx 'module.prop' \
    || { echo "ERROR: module.prop not found at ZIP root"; rm -f "$DEST"; exit 1; }
  echo "module.prop OK"
  printf 'STATE=running PID=%s PCT=100 GOT=%s TOTAL=%s NAME=%s DETAIL=installing\n' \
    "$$" "$_SZ" "$_SZ" "$F" > "$ZAMR_STATE.tmp" 2>/dev/null
  mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
  R=$(root_kind)
  echo "Root: $R"
  case "$R" in
    apatch)
      APD=$(_bin apd /data/adb/ap/bin/apd)
      [ -n "$APD" ] || { echo "ERROR: apd missing"; exit 1; }
      echo "Installing via $APD ..."
      "$APD" module install "$DEST" || { echo "ERROR: apd install failed"; exit 1; }
      ;;
    magisk)
      MK=$(_bin magisk /data/adb/magisk/magisk /sbin/magisk)
      [ -n "$MK" ] || { echo "ERROR: magisk missing"; exit 1; }
      echo "Installing via $MK ..."
      "$MK" --install-module "$DEST" || { echo "ERROR: magisk install failed"; exit 1; }
      ;;
    kernelsu)
      KS=$(_bin ksud /data/adb/ksud /data/adb/kernelsu/ksud)
      [ -n "$KS" ] || { echo "ERROR: ksud missing"; exit 1; }
      echo "Installing via $KS ..."
      "$KS" module install "$DEST" || { echo "ERROR: ksud install failed"; exit 1; }
      ;;
    *) echo "ERROR: unsupported root"; exit 1 ;;
  esac
  timeline_log module "ZAMR module installed: ${NM:-$ID} (${R})"
  echo "OK"
}

zamr_worker() {
  _LINE="$1"
  printf 'STATE=running PID=%s DETAIL=running\n' "$$" > "$ZAMR_STATE.tmp" 2>/dev/null
  mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
  : > "$ZAMR_LOG" 2>/dev/null
  echo "Installation started (PID $$)" >> "$ZAMR_LOG" 2>/dev/null
  if zamr_run "$_LINE" >> "$ZAMR_LOG" 2>&1; then
    printf 'STATE=done DETAIL=ok\n' > "$ZAMR_STATE.tmp" 2>/dev/null
  else
    printf 'STATE=failed DETAIL=failed\n' > "$ZAMR_STATE.tmp" 2>/dev/null
  fi
  mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
}

zamr_vlist() {
  N="${1:-}"
  if case "$N" in ''|*[!0-9]*) true ;; *) false ;; esac; then
    _LINE=$(awk -v id="$N" -F '\t' '$1==id { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || _LINE=$(grep -m1 -F "$N" "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || {
      _NNORM=$(printf '%s' "$N" | tr -d '-')
      [ -n "$_NNORM" ] || _NNORM=$N
      _LINE=$(awk -v nid="$_NNORM" -F '\t' '{x=$1; gsub(/-/,"",x); if(x==nid){print;exit}}' "$ZAMR_LINES" 2>/dev/null)
    }
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  else
    [ -f "$ZAMR_LINES" ] || zamr_fail ZAMR_NO_INDEX
    _LINE=$(sed -n "${N}p" "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  fi
  _ID=$(printf '%s' "$_LINE" | cut -f1)
  # Prefer the GitHub release API for the full list; fall back to modules.json.
  _URL=$(printf '%s' "$_LINE" | cut -f7)
  _REPO=$(printf '%s' "$_URL" | sed -n 's#https://github.com/\([^/]*/[^/]*\)/.*#\1#p')
  _CACHE="$ROOT/.zamr-gh-$(printf '%s' "$_REPO" | sha256sum 2>/dev/null | cut -c1-8)"
  _SRC="$ZAMR_VERSIONS"
  if [ -n "$_REPO" ]; then
    _AGE=9999
    if [ -f "$_CACHE" ]; then
      _MT=$(stat -c %Y "$_CACHE" 2>/dev/null)
      case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
      _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
      _AGE=$((_NOW - _MT))
    fi
    if [ ! -f "$_CACHE" ] || [ "$_AGE" -lt 0 ] || [ "$_AGE" -gt 300 ]; then
      curl -fsSL -H 'Accept: application/vnd.github+json' --connect-timeout 8 --max-time 15 \
        "https://api.github.com/repos/$_REPO/releases?per_page=100" > "$_CACHE.tmp.$$" 2>/dev/null
      if [ -s "$_CACHE.tmp.$$" ]; then
        _AWK="$ROOT/.zamr-gh.$$.awk"
        cat > "$_AWK" <<'EOF'
BEGIN { FS = "\"" }
/"tag_name":/ {
  tag = $4;
  skip = 0;
  if (tag ~ /[Dd][Ee][Bb][Uu][Gg]/) skip = 1;
}
/"draft":/ { if ($0 ~ /true/) skip = 1 }
/"prerelease":/ { if ($0 ~ /true/) skip = 1 }
/"browser_download_url":/ {
  if (!skip) {
    u = $4;
    if (u ~ /\.zip$/ && u !~ /[Dd][Ee][Bb][Uu][Gg]/)
      print mid "\t" tag "\t" u;
  }
}
EOF
        awk -v mid="$_ID" -f "$_AWK" "$_CACHE.tmp.$$" > "$_CACHE.tmp.$$.out" 2>/dev/null && mv -f "$_CACHE.tmp.$$.out" "$_CACHE"
        rm -f "$_AWK" 2>/dev/null
      fi
      rm -f "$_CACHE.tmp.$$" "$_CACHE.tmp.$$.out" 2>/dev/null
    fi
    if [ -s "$_CACHE" ]; then _SRC="$_CACHE"; fi
  fi
  _OUT=$(tr -d '\001-\010\013-\037' < "$_SRC" | awk -v id="$_ID" '
    BEGIN { FS="\t"; sep=""; n=0 }
    $1 != id { next }
    {
      a=$1; b=$2; c=$3
      gsub(/\\/, "\\\\", a); gsub(/"/, "\\\"", a)
      gsub(/\\/, "\\\\", b); gsub(/"/, "\\\"", b)
      gsub(/\\/, "\\\\", c); gsub(/"/, "\\\"", c)
      printf "%s{\"id\":\"%s\",\"version\":\"%s\",\"url\":\"%s\"}", sep, a, b, c
      sep=","
      n++
    }
    END { printf "\t%d", n }
  ')
  _N=${_OUT##*	}
  _LIST=${_OUT%	*}
  _JSON='{"count":'$_N',"list":['$_LIST']}'
  say_json "$_JSON"
}

zamr_install() {
  N="${1:-}"
  V="${2:-1}"
  case "$V" in ''|*[!0-9]*) V=1 ;; esac
  if case "$N" in ''|*[!0-9]*) true ;; *) false ;; esac; then
    # ID-based lookup, then exact-name fallback.
    _LINE=$(awk -v id="$N" -F '\t' '$1==id { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || _LINE=$(awk -v nm="$N" -F '\t' '$2==nm { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || {
      _NNORM=$(printf '%s' "$N" | tr -d '-')
      [ -n "$_NNORM" ] || _NNORM=$N
      _LINE=$(awk -v nid="$_NNORM" -F '\t' '{x=$1; gsub(/-/,"",x); if(x==nid){print;exit}}' "$ZAMR_LINES" 2>/dev/null)
    }
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  else
    [ -f "$ZAMR_LINES" ] || zamr_fail ZAMR_NO_INDEX
    _LINE=$(sed -n "${N}p" "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  fi
  _ID=$(printf '%s' "$_LINE" | cut -f1)
  _URL=$(printf '%s' "$_LINE" | cut -f7)
  _REPO=$(printf '%s' "$_URL" | sed -n 's#https://github.com/\([^/]*/[^/]*\)/.*#\1#p')
  _VS="$ZAMR_VERSIONS"
  if [ -n "$_REPO" ]; then
    _VCACHE="$ROOT/.zamr-gh-$(printf '%s' "$_REPO" | sha256sum 2>/dev/null | cut -c1-8)"
    if [ -s "$_VCACHE" ]; then _VS="$_VCACHE"; fi
  fi
  _VL=$(awk -v id="$_ID" -F '\t' '$1==id { print }' "$_VS" 2>/dev/null | sed -n "${V}p")
  [ -n "$_VL" ] || zamr_fail "ZAMR_BAD_VERSION:$V"
  _URL=$(printf '%s' "$_VL" | cut -f3)
  [ -n "$_URL" ] || zamr_fail ZAMR_BAD_VERSION
  _LINE=$(printf '%s' "$_LINE" | awk -F'\t' -v u="$_URL" 'BEGIN{OFS="\t"} {$7=u; print}')
  if [ -f "$ZAMR_STATE" ] && grep -q '^STATE=running' "$ZAMR_STATE" 2>/dev/null; then
    _PID=$(sed -n 's/.*PID=\([0-9]*\).*/\1/p' "$ZAMR_STATE" 2>/dev/null)
    if [ -n "$_PID" ] && kill -0 "$_PID" 2>/dev/null; then zamr_fail ZAMR_BUSY; fi
  fi
  lock_acquire zamr_install || zamr_fail ZAMR_BUSY
  command -v setsid >/dev/null 2>&1 || { lock_release zamr_install; zamr_fail NO_SETSID; }
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$ZAMR_STATE.tmp" 2>/dev/null
  mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
  setsid sh "$0" zamr-worker "$_LINE" </dev/null >/dev/null 2>&1 &
  _WPID=$!
  printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$_WPID" > "$ZAMR_STATE.tmp" 2>/dev/null
  mv -f "$ZAMR_STATE.tmp" "$ZAMR_STATE" 2>/dev/null
  lock_release zamr_install
  say "STARTED=1"
}

zamr_info() {
  N="${1:-}"
  if case "$N" in ''|*[!0-9]*) true ;; *) false ;; esac; then
    _LINE=$(awk -v id="$N" -F '\t' '$1==id { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || _LINE=$(grep -m1 -F "$N" "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || _LINE=$(awk -v nm="$N" -F '\t' '$2==nm { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || {
      _NNORM=$(printf '%s' "$N" | tr -d '-')
      [ -n "$_NNORM" ] || _NNORM=$N
      _LINE=$(awk -v nid="$_NNORM" -F '\t' '{x=$1; gsub(/-/,"",x); if(x==nid){print;exit}}' "$ZAMR_LINES" 2>/dev/null)
    }
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  else
    [ -f "$ZAMR_LINES" ] || zamr_fail ZAMR_NO_INDEX
    _LINE=$(sed -n "${N}p" "$ZAMR_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || zamr_fail "ZAMR_BAD_ENTRY:$N"
  fi
  _OLDIFS=$IFS
  IFS="$(printf '\t')"
  case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
  set -- $_LINE
  [ "$_NOGLOB" = on ] || set +f
  IFS=$_OLDIFS
  ID="$1"; NM="$2"; VR="$3"; AU="$5"
  VR=$(zamr_latest_ver "$_LINE")
  INST=none
  UPD=no
  for _m in /data/adb/modules/*; do
    [ -d "$_m" ] || continue
    [ "${_m##*/}" = "$ID" ] || continue
    INST=$(awk -F= '$1=="version"{print $2; exit}' "$_m/module.prop" 2>/dev/null)
    [ -n "$INST" ] || INST=unknown
    break
  done
  if [ "$INST" != none ] && [ -n "$VR" ]; then
    _C=$(_vercmp "$VR" "$INST")
    # A bare tag like "20221133" cannot be ranked against a dotted version.
    if [ "$_C" = 1 ]; then
      case "$VR" in *.*) ;; *) case "$INST" in *.*) _C=0 ;; esac ;; esac
    fi
    [ "$_C" = 1 ] && UPD=yes
  fi
  say_json "{\"name\":\"$(_jsonesc "$NM")\",\"version\":\"$(_jsonesc "$VR")\",\"author\":\"$(_jsonesc "$AU")\",\"installed\":\"$(_jsonesc "$INST")\",\"update\":\"$UPD\"}"
}

zamr_updates() {
  [ -f "$ZAMR_LINES" ] || { say_json '{"count":0,"list":[],"checked":0}'; return; }
  _F="$ROOT/.mods-upd.tmp.$$"
  _NL="$ROOT/.mods-upd.need.$$"
  : > "$_F" 2>/dev/null
  : > "$_NL" 2>/dev/null
  _C=0
  for _m in /data/adb/modules/*; do
    [ -d "$_m" ] || continue
    [ -f "$_m/module.prop" ] || continue
    _ID=${_m##*/}
    _VR=$(sed -n 's/^version=//p' "$_m/module.prop" 2>/dev/null | head -1)
    _NM=$(sed -n 's/^name=//p' "$_m/module.prop" 2>/dev/null | head -1)
    # Match by module id first, then by the exact module name (ids can differ
    # from the index; substring matches would falsely attach similar modules).
    _ZL=$(awk -v id="$_ID" -F '\t' '$1==id { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    if [ -z "$_ZL" ] && [ -n "$_NM" ]; then
      _ZL=$(awk -v nm="$_NM" -F '\t' '$2==nm { print; exit }' "$ZAMR_LINES" 2>/dev/null)
    fi
    [ -n "$_ZL" ] || continue
    _C=$((_C + 1))
    _KID=$(printf '%s' "$_ZL" | cut -f1)
    [ -n "$_KID" ] || _KID=$_ID
    printf '%s|%s|%s\n' "$_ZL" "$_VR" "$_KID" >> "$_NL" 2>/dev/null
  done
  _RN=0
  # Parallel GitHub lookups in waves of 4; each result lands in its own file.
  while IFS='|' read -r _ZL _VR _KID; do
    _RN=$((_RN+1))
    ( zamr_latest_ver "$_ZL" > "$_F.av.$_RN" ) &
    if [ $((_RN % 4)) -eq 0 ]; then wait; fi
  done < "$_NL"
  wait
  _RN=0
  while IFS='|' read -r _ZL _VR _KID; do
    _RN=$((_RN+1))
    _AV=$(cat "$_F.av.$_RN" 2>/dev/null)
    _NM=$(printf '%s' "$_ZL" | cut -f2)
    [ -n "$_AV" ] || continue
    # Only a real newer version is an update (never the same or an older one).
    _VC=$(_vercmp "$_AV" "$_VR")
    # A bare tag like "20221133" cannot be ranked against a dotted version.
    if [ "$_VC" = 1 ]; then
      case "$_AV" in *.*) ;; *) case "$_VR" in *.*) _VC=0 ;; esac ;; esac
    fi
    [ "$_VC" = 1 ] || continue
    printf '%s|%s|%s|%s\n' "$_KID" "$_NM" "$_VR" "$_AV" >> "$_F" 2>/dev/null
  done < "$_NL"
  rm -f "$_NL" "$_F.av."* 2>/dev/null
  _N=$(wc -l < "$_F" 2>/dev/null); case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
  _J='{"count":0,"list":[],"checked":'$_C'}'
  if [ -s "$_F" ]; then
    _OUT=$(tr -d '\001-\011\013-\037' < "$_F" | awk '
      BEGIN { FS="|"; sep=""; n=0 }
      {
        if ($1 == "") next
        a=$1; b=$2; c=$3; d=$4
        gsub(/\\/, "\\\\", a); gsub(/"/, "\\\"", a)
        gsub(/\\/, "\\\\", b); gsub(/"/, "\\\"", b)
        gsub(/\\/, "\\\\", c); gsub(/"/, "\\\"", c)
        gsub(/\\/, "\\\\", d); gsub(/"/, "\\\"", d)
        printf "%s{\"id\":\"%s\",\"name\":\"%s\",\"installed\":\"%s\",\"available\":\"%s\"}", sep, a, b, c, d
        sep=","
        n++
      }
      END { printf "\t%d", n }
    ')
    _PL=${_OUT##*	}
    _PLIST=${_OUT%	*}
    _J='{"count":'$_PL',"list":['$_PLIST'],"checked":'$_C'}'
  fi
  rm -f "$_F" 2>/dev/null
  cache_set zamr.upd "$_J" 2>/dev/null
  say_json "$_J"
}

modules_list() {
  _F="$ROOT/.mods.tmp.$$"
  : > "$_F" 2>/dev/null
  _APD=$(_bin apd /data/adb/ap/bin/apd)
  if [ -n "$_APD" ]; then
    # APatch is the authoritative source: parse `apd module list` JSON.
    "$_APD" module list 2>/dev/null | awk '
      BEGIN { FS="\""; inobj=0; id=""; nm=""; vr=""; en="" }
      /^  \{/ { inobj=1; id=""; nm=""; vr=""; en="" }
      inobj && /"id": "/ { id=$4 }
      inobj && /"name": "/ { nm=$4 }
      inobj && /"version": "/ { vr=$4 }
      inobj && /"enabled": "/ { en=$4 }
      /^  \}/ { if (inobj && id != "") {
        if (nm=="") nm=id
        if (en=="") en="yes"
        else if (en=="true") en="yes"
        else if (en=="false") en="no"
        printf "%s|%s|%s|%s\n", id, nm, vr, en
      } inobj=0 }
    ' >> "$_F" 2>/dev/null
  else
    for _m in /data/adb/modules/*; do
      [ -d "$_m" ] || continue
      [ -f "$_m/module.prop" ] || continue
      _ID=${_m##*/}
      _NM=$(awk -F= '$1=="name"{print $2; exit}' "$_m/module.prop" 2>/dev/null)
      _VR=$(awk -F= '$1=="version"{print $2; exit}' "$_m/module.prop" 2>/dev/null)
      [ -n "$_NM" ] || _NM=$_ID
      [ -n "$_VR" ] || _VR=""
      _EN=yes
      [ -f "$_m/disable" ] && _EN=no
      printf '%s|%s|%s|%s\n' "$_ID" "$_NM" "$_VR" "$_EN" >> "$_F" 2>/dev/null
    done
  fi
  _OUT=$(tr -d '\001-\011\013-\037' < "$_F" | awk '
    BEGIN { FS="|"; sep=""; n=0 }
    {
      if ($1 == "") next
      id=$1; nm=$2; vr=$3; en=$4
      gsub(/\\/, "\\\\", id); gsub(/"/, "\\\"", id)
      gsub(/\\/, "\\\\", nm); gsub(/"/, "\\\"", nm)
      gsub(/\\/, "\\\\", vr); gsub(/"/, "\\\"", vr)
      gsub(/\\/, "\\\\", en); gsub(/"/, "\\\"", en)
      printf "%s{\"id\":\"%s\",\"name\":\"%s\",\"version\":\"%s\",\"enabled\":\"%s\"}", sep, id, nm, vr, en
      sep=","
      n++
    }
    END { printf "\t%d", n }
  ')
  _N=${_OUT##*	}
  _LIST=${_OUT%	*}

  rm -f "$_F" 2>/dev/null
  _JSON='{"count":'$_N',"list":['$_LIST']}'
  cache_set mods "$_JSON" 2>/dev/null
  say_json "$_JSON"
}

# --- rdes Updater: download module release ZIPs from GitHub --------------------
# The GitHub releases API has no SHA-256, so downloads are verified against the
# announced size; a .sha256 sidecar is written by the range worker for later
# local verification. Read-only: downloads never flash or reboot.
RDES_UPD_CACHE="$ROOT/rdes-upd.json"
RDES_UPD_MARK="$ROOT/.rdes-upd.mark"
RDES_UPD_LINES="$ROOT/.rdes-upd-lines"
RDES_UPD_STATE="$DIR/.rdes-upd-status"
RDES_UPD_PARTS="$DIR/.rdes-upd-parts"

rdes_upd_worker() {
  OTA_STATE="$RDES_UPD_STATE" OTA_PARTS="$RDES_UPD_PARTS" ota_worker "$@"
}

rdes_upd_busy() {
  [ -f "$RDES_UPD_STATE" ] || return 1
  grep -q '^STATE=running' "$RDES_UPD_STATE" || return 1
  [ -f "$RDES_UPD_PARTS/worker.pid" ] || return 1
  kill -0 "$(cat "$RDES_UPD_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
}

rdes_upd_fetch() {
  # Cache the release list for 5 minutes so new releases show up quickly
  # while still avoiding a GitHub API call on every open.
  if [ -s "$RDES_UPD_CACHE" ] && [ -f "$RDES_UPD_MARK" ]; then
    _OLD=$(cat "$RDES_UPD_MARK" 2>/dev/null)
    _NOW=$(date +%s 2>/dev/null)
    if [ -n "$_OLD" ] && [ -n "$_NOW" ] && [ $((_NOW - _OLD)) -ge 0 ] && [ $((_NOW - _OLD)) -lt 300 ]; then
      cat "$RDES_UPD_CACHE"
      return 0
    fi
  fi
  mkdir -p "$ROOT" || return 1
  curl -fLsS --connect-timeout 15 --max-time 60 \
    "https://api.github.com/repos/zelect0r/rdes/releases?per_page=10" \
    2>/dev/null > "$RDES_UPD_CACHE.tmp" || return 1
  [ -s "$RDES_UPD_CACHE.tmp" ] || return 1
  grep -q '"tag_name"' "$RDES_UPD_CACHE.tmp" || return 1
  mv -f "$RDES_UPD_CACHE.tmp" "$RDES_UPD_CACHE" || return 1
  date +%s > "$RDES_UPD_MARK" 2>/dev/null
  cat "$RDES_UPD_CACHE"
}

rdes_upd_lines() {
  cat "$RDES_UPD_CACHE" | awk '
    /"tag_name"[[:space:]]*:/ {
      tag=$0; sub(/.*"tag_name"[[:space:]]*:[[:space:]]*"/,"",tag); sub(/".*/,"",tag)
    }
    /"published_at"[[:space:]]*:/ {
      pub=$0; sub(/.*"published_at"[[:space:]]*:[[:space:]]*"/,"",pub)
      sub(/".*/,"",pub); date=substr(pub,1,10)
    }
    /"name"[[:space:]]*:[[:space:]]*"rdes(-[^"]*)?\.zip"/ {
      inasset=1; size=0; url=""; next
    }
    inasset && /"size"[[:space:]]*:/ {
      s=$0; gsub(/[^0-9]/,"",s); size=s
    }
    inasset && /"browser_download_url"[[:space:]]*:/ {
      u=$0; sub(/.*"browser_download_url"[[:space:]]*:[[:space:]]*"/,"",u)
      sub(/".*/,"",u); url=u
      if (tag != "" && date != "" && size > 0 && url != "")
        printf "%s|%s|%s|%s\n", tag, date, size, url
      inasset=0
    }
  ' | while IFS='|' read -r t d z u; do
    case "$z" in ''|*[!0-9]*) continue ;; esac
    # Portable version-key sort: pad each dotted component to three digits.
    _vk=$(printf '%s' "${t#v}" | awk -F. '{ k=""; for (i=1;i<=3;i++) k=k sprintf("%03d", ($i+0)); print k }')
    [ -n "$_vk" ] || _vk=000000000
    printf '%s\t%s|%s|%s|%s\n' "$_vk" "$t" "$d" "$z" "$u"
  done | sort -r | sed 's/^[^\t]*\t//'
}

action_status() {
    _BLD=$(stat -c %y "$MODDIR/webroot/index.html" 2>/dev/null | cut -d' ' -f1 | tr -d '-')
    [ -n "$_BLD" ] || _BLD=unknown
    _VER=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -1)
    [ -n "$_VER" ] || _VER=unknown
    S=$(slot)
    B=$(bootdev "$S")
    OFF=$(off_image)
    ON=$(on_image)
    # Boot-state detection scans the whole boot partition; cache it briefly so
    # the first status after opening the WebUI loads fast.
    _BSC="$ROOT/.boot-state-cache"
    _BSV=
    if [ -f "$_BSC" ]; then
      _BSMT=$(stat -c %Y "$_BSC" 2>/dev/null)
      case "$_BSMT" in ''|*[!0-9]*) _BSMT=0 ;; esac
      _BSNOW=$(date '+%s' 2>/dev/null); case "$_BSNOW" in ''|*[!0-9]*) _BSNOW=0 ;; esac
      if [ $((_BSNOW - _BSMT)) -le 15 ]; then
        _BSV=$(cat "$_BSC" 2>/dev/null)
      fi
    fi
    if [ -z "$_BSV" ]; then
      if [ -n "$B" ] && [ -e "$B" ] && boot_is_patched "$B"; then _BSV=on; else _BSV=off; fi
      printf '%s\n' "$_BSV" > "$_BSC.tmp" 2>/dev/null && mv -f "$_BSC.tmp" "$_BSC" 2>/dev/null
    fi
    BSD=$_BSV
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
    KBP=no
    KPV=$(settings get secure "$PIFKEY" 2>/dev/null)
    pif_value_valid "$KPV" && KBP=yes
    if [ "$KBP" = no ]; then
      [ -f "$KBPIFPATH" ] && pif_valid "$(cat "$KBPIFPATH" 2>/dev/null)" && KBP=yes
    fi
    if [ "$KBP" = no ]; then
      PSRC=$(kb_pif_source 2>/dev/null)
      [ -n "$PSRC" ] && pif_valid "$PSRC" && KBP=yes
    fi
    [ -f "$KBPIFPATH" ] && KBPATH=$(cat "$KBPIFPATH" 2>/dev/null) || KBPATH=none
    # Detect the ROM once: lineageos_detected() itself calls
    # crdroid_detected(), so computing CR first avoids running the property
    # scan twice per status call.
    if crdroid_detected; then CR=yes; else CR=no; fi
    if [ "$CR" = yes ]; then
      LOS=no
    elif lineageos_detected; then
      LOS=yes
    else
      LOS=no
    fi
    SU_DONE=none
    if [ -f "$ROOT/sysupd-done" ]; then
      _SD=$(cat "$ROOT/sysupd-done" 2>/dev/null)
      case "$_SD" in a|b) SU_DONE=$_SD ;; esac
    fi
    LOS_DONE=none
    if [ -f "$ROOT/losupd-done" ]; then
      _LD=$(cat "$ROOT/losupd-done" 2>/dev/null)
      case "$_LD" in a|b) LOS_DONE=$_LD ;; esac
    fi
    # Battery and Wi-Fi state for the download/flash warnings in the WebUI.
    _BAT=/sys/class/power_supply/battery
    BAT_PCT=0
    [ -r "$_BAT/capacity" ] && BAT_PCT=$(cat "$_BAT/capacity" 2>/dev/null)
    case "$BAT_PCT" in ''|*[!0-9]*) BAT_PCT=0 ;; esac
    BAT_CHARGING=no
    if [ -r "$_BAT/status" ]; then
      _BS=$(cat "$_BAT/status" 2>/dev/null)
      case "$_BS" in *[Cc]harging*) BAT_CHARGING=yes ;; esac
    fi
    WIFI=no
    if [ -e /sys/class/net/wlan0 ] && [ -r /sys/class/net/wlan0/carrier ]; then
      [ "$(cat /sys/class/net/wlan0/carrier 2>/dev/null)" = 1 ] && WIFI=yes
    fi
    # APatch/Magisk WebUI exec() returns only the LAST line (libsu fastCmd),
    # therefore the whole status must fit into a single line.
    say "SLOT=${S:-unknown} BOOT=${B:-unknown} BOOT_STATE=$BSD OFF_IMG=${OFF:-missing} OFF_OK=$OOK ON_IMG=${ON:-missing} ON_OK=$NOK ZIP=$ZIP ORS=$ORS ENCRYPTED=$ENC PENDING=$PEND HOOK=$HOOK DEFAULT_ON=$DON DEFAULT_OFF=$DOFF KB_SOURCE=$KBS KB_PATH=${KBS_PATH:-none} KB_IMPORTED=$KBI KB_BACKUP=$KBB KB_KEY=${KBK:-none} KB_FORMAT=${KBF:-none} KB_PIF=$KBP KB_PIF_PATH=${KBPATH:-none} CR=$CR LOS=$LOS SU_DONE=$SU_DONE LOS_DONE=$LOS_DONE BAT_PCT=$BAT_PCT BAT_CHARGING=$BAT_CHARGING WIFI=$WIFI VER=$_VER BUILD=$_BLD"
}

action_log() {
    LOGNAME=${2:-}
    case "$LOGNAME" in
      actions) LOGF=$ROOT/sysupd-actions.log ;;
      sysupd) LOGF=$ROOT/sysupd.log ;;
      losupd) LOGF=$ROOT/losupd.log ;;
      *) payload_fail "LOG_UNKNOWN" ;;
    esac
    if [ -s "$LOGF" ]; then
      _LSZ=$(wc -c < "$LOGF" 2>/dev/null)
      case "$_LSZ" in ''|*[!0-9]*) _LSZ=0 ;; esac
      if [ "$_LSZ" -gt 262144 ]; then
        _LTMP=$ROOT/.log-view.$$
        tail -c 262144 "$LOGF" > "$_LTMP" 2>/dev/null || payload_fail "LOG_MISSING"
        LOGF=$_LTMP
      else
        _LTMP=
      fi
      _LB64=$(base64 < "$LOGF" 2>/dev/null | tr -d '\n')
      [ -n "$_LTMP" ] && rm -f "$_LTMP" 2>/dev/null
      say "LOG_B64=$_LB64"
    else
      say "LOG_B64="
    fi
}

action_log_clear() {
    LOGNAME=${2:-}
    case "$LOGNAME" in
      actions) LOGF=$ROOT/sysupd-actions.log ;;
      sysupd) LOGF=$ROOT/sysupd.log ;;
      losupd) LOGF=$ROOT/losupd.log ;;
      *) payload_fail "LOG_UNKNOWN" ;;
    esac
    rm -f "$LOGF" 2>/dev/null
    say "OK_LOG_CLEARED"
}

action_flash_stats() {
    # Summarize recorded flash outcomes from the actions log. Lines look like
    # "2026-12-05 00:20:26 recovery OK slot=a ... sha=..." or "... FAIL ...".
    _FSLOG=$ROOT/sysupd-actions.log
    if [ ! -f "$_FSLOG" ]; then
      say "FLASHES=0 LAST=none OK=0 FAIL=0 RATE=0"
      exit 0
    fi
    set -- $(awk '
      / (recovery|boot|recovery-reflash|recovery-flash-both) (OK|FAIL) / {
        if ($4 == "OK") ok++
        else fail++
        last = $1 " " $2
      }
      END {
        total = ok + fail
        rate = (total > 0) ? int(ok * 100 / total + 0.5) : 0
        print ok+0, fail+0, rate, last
      }
    ' "$_FSLOG")
    _FOK=${1:-0}
    _FFAIL=${2:-0}
    _FRATE=${3:-0}
    _FLAST=${4:-none}${5:+ $5}
    _FTOTAL=$((_FOK + _FFAIL))
    say "FLASHES=$_FTOTAL LAST=$_FLAST OK=$_FOK FAIL=$_FFAIL RATE=$_FRATE"
}

action_prepare() {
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
      B=$(bootdev) || { say 'ERROR=BOOTDEV_FAILED'; exit 1; }
      [ -e "$B" ] || { say 'ERROR=BOOT_DEV_MISSING'; exit 1; }
      dd if="$B" of="$ROOT/images/boot-on.img" bs=4M 2>/dev/null || { say 'ERROR=DUMP_FAILED'; exit 1; }
    fi
    if [ ! -f "$ROOT/images/boot-off.img" ] && [ -f /data/adb/ap/ori.img ]; then
      cp /data/adb/ap/ori.img "$ROOT/images/boot-off.img" 2>/dev/null
    fi
    say "OK"
}

action_disable() {
    lock_acquire disable || { say 'ERROR=BUSY'; exit 1; }
    if [ ! -f "$MARK" ]; then
      : > "$MARK" 2>/dev/null
      say "CONFIRM"
      exit 0
    fi
    # Back up both recovery slots only after the two-tap confirmation, so the
    # first tap returns immediately instead of reading two partitions.
    backup_recoveries
    OFF=$(off_image)
    if ! magic_ok "$OFF"; then
      rm -f "$MARK"
      lock_release disable
      say "ERROR: kein gueltiges boot.img (ANDROID! fehlt)."
      exit 1
    fi
    B=$(bootdev) || { rm -f "$MARK"; lock_release disable; say "ERROR: Boot-Slot unbekannt."; exit 1; }
    [ -e "$B" ] || { rm -f "$MARK"; lock_release disable; say "ERROR: $B fehlt."; exit 1; }
    ON=$(on_image)
    # on_image() already searched dumps/Download; falling back to the default
    # image means no user image exists. This replaces a second full scan via
    # have_on_image().
    if [ "$ON" = "$ROOT/images/boot-on.img" ]; then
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
      lock_release disable
      say "ERROR: ORS nicht schreibbar."
      exit 1
    fi
    sysdiff_capture >/dev/null 2>&1 || :
    if ! dd if="$OFF" of="$B" bs=4M 2>/dev/null; then
      rm -f "$MARK"
      lock_release disable
      say "ERROR: dd fehlgeschlagen."
      exit 1
    fi
    sync
    # Read back the written partition so a silent short write or a wrong
    # target fails loudly instead of leaving the device in an unknown state.
    if ! _VR=$(verify_write "$OFF" "$B"); then
      rm -f "$MARK"
      lock_release disable
      say "ERROR: Verifikation des Stock-Images fehlgeschlagen."
      exit 1
    fi
    rm -f "$MARK" "$ROOT/.boot-state-cache"
    if play_reset >/dev/null 2>&1; then
      PLAYMSG=' Play-Daten zurueckgesetzt.'
    else
      PLAYMSG=' Hinweis: Play-Reset nicht moeglich.'
    fi
    timeline_log root disable ok img=$OFF
    lock_release disable
    say "OK: Stock-Image geflasht. Nach Reboot ist Root aus. OrangeFox booten -> gepatchtes Image wird per Startup-Hook automatisch zurueckgespielt.$PLAYMSG"
}

action_enable() {
    lock_acquire enable || { say 'ERROR=BUSY'; exit 1; }
    ON=$(on_image)
    if ! magic_ok "$ON"; then
      lock_release enable
      say "ERROR: kein gueltiges gepatchtes Image (ANDROID! fehlt)."
      exit 1
    fi
    B=$(bootdev) || { lock_release enable; say "ERROR: Boot-Slot unbekannt."; exit 1; }
    [ -b "$B" ] || { lock_release enable; say "ERROR: $B ist kein Block-Geraet."; exit 1; }
    sysdiff_capture >/dev/null 2>&1 || :
    if ! dd if="$ON" of="$B" bs=4M 2>/dev/null; then
      lock_release enable
      say "ERROR: dd fehlgeschlagen."
      exit 1
    fi
    sync
    # Read back the written partition so a silent short write is detected.
    if ! _VR=$(verify_write "$ON" "$B"); then
      lock_release enable
      say "ERROR: Verifikation des Root-Images fehlgeschlagen."
      exit 1
    fi
    rm -f "$ROOT/.boot-state-cache"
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
      timeline_log root enable ok kb=handback-failed
      lock_release enable
      say "ERROR: Root-Image geflasht, aber Keybox-Rueckgabe unvollständig: ${KBMSG#ERROR: }$PLAYMSG"
    else
      timeline_log root enable ok kb=handback-ok
      lock_release enable
      say "OK: Root-Image geflasht, ausstehender Disable entfernt. Nach Reboot ist Root an. $KBMSG$PLAYMSG"
    fi
}

action_restore() {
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
    timeline_log restore defaults-copied
    say "OK: Defaults in den Ordner kopiert (vorhandene Dateien blieben unberuehrt)."
}

action_hook_update() {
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
}

action_restore_script_update() {
    lock_acquire restore_script || { say 'ERROR=BUSY'; exit 1; }
    restore_script_update || { lock_release restore_script; exit 1; }
    lock_release restore_script
    say "OK_HOOK_UPDATED"
}

action_hook_update_worker() {
    case "$2" in
      hook-update|restore-script-update) hook_update_worker "$2" || exit 1 ;;
      *) say 'ERROR: Ungueltiger Hook-Auftrag.'; exit 1 ;;
    esac
}

action_hook_update_start() {
    lock_acquire hook_start || { say 'ERROR=BUSY'; exit 1; }
    case "$2" in
      hook-update|restore-script-update) _TASK=$2 ;;
      *) lock_release hook_start; say 'ERROR: Ungueltiger Hook-Auftrag.'; exit 1 ;;
    esac
    mkdir -p "$ROOT" 2>/dev/null || { lock_release hook_start; say 'ERROR: Statusordner konnte nicht erstellt werden.'; exit 1; }
    if hook_update_busy; then lock_release hook_start; say 'RUNNING=1'; exit 0; fi
    command -v setsid >/dev/null 2>&1 || { lock_release hook_start; say 'ERROR: setsid fehlt.'; exit 1; }
    rm -f "$HOOK_UPDATE_STATE" "$HOOK_UPDATE_LOG" 2>/dev/null
    setsid sh "$0" hook-update-worker "$_TASK" </dev/null >/dev/null 2>&1 &
    lock_release hook_start
    say 'STARTED=1'
}

action_hook_update_status() {
    hook_update_status
}

action_hook_update_result() {
    _B=$(tail -c 16384 "$HOOK_UPDATE_LOG" 2>/dev/null | base64 -w0 2>/dev/null)
    [ -n "$_B" ] && say "LOG_B64=$_B" || say 'ERROR: Kein Ergebnis des Hook-Auftrags vorhanden.'
}

action_doctor() {
    # Read-only pre-flight check. Nothing is written or flashed here.
    if _V=$(cache_get doc 3); then say "$_V"; return; fi
    S=$(slot)
    OFHOOK=$(recovery_hook_state "$S")
    B=$(bootdev "$S")
    OFF=$(off_image)
    ON=$(on_image)
    ST=/data/unencrypted/rdes-on.img
    [ -f "$ST" ] || ST=/data/cache/rdes-on.img
    [ -n "$S" ] && SOK=yes || SOK=no
    [ -n "$B" ] && [ -e "$B" ] && DOK=yes || DOK=no
    magic_ok "$B" && BM=yes || BM=no
    BP=no
    _BSC="$ROOT/.boot-state-cache"
    _BFRESH=no
    if [ -f "$_BSC" ]; then
      _BSMT=$(stat -c %Y "$_BSC" 2>/dev/null); case "$_BSMT" in ''|*[!0-9]*) _BSMT=0 ;; esac
      _BSNOW=$(date '+%s' 2>/dev/null); case "$_BSNOW" in ''|*[!0-9]*) _BSNOW=0 ;; esac
      if [ $((_BSNOW - _BSMT)) -le 15 ]; then
        case "$(cat "$_BSC" 2>/dev/null)" in on) BP=yes ;; off) BP=no ;; esac
        _BFRESH=yes
      fi
    fi
    if [ "$_BFRESH" = no ]; then
      [ -n "$B" ] && [ -e "$B" ] && boot_is_patched "$B" && BP=yes || BP=no
      printf '%s\n' "$BP" > "$_BSC.tmp" 2>/dev/null && mv -f "$_BSC.tmp" "$_BSC" 2>/dev/null
    fi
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
      _BSCF=no
      if [ "$BP" = yes ] || [ "$BM" = yes ]; then
        _BSCS="$ROOT/.boot-sha-cache"
        if [ -f "$_BSCS" ]; then
          _BSMT=$(stat -c %Y "$_BSCS" 2>/dev/null); case "$_BSMT" in ''|*[!0-9]*) _BSMT=0 ;; esac
          _BSNOW=$(date '+%s' 2>/dev/null); case "$_BSNOW" in ''|*[!0-9]*) _BSNOW=0 ;; esac
          if [ $((_BSNOW - _BSMT)) -le 15 ]; then
            _BC=$(cat "$_BSCS" 2>/dev/null)
            case "$_BC" in ''|*[!0-9a-f]*|none) ;; *) BH=$_BC; _BSCF=yes ;; esac
          fi
        fi
        [ "$_BSCF" = no ] && [ "$DOK" = yes ] && BH=$(hash_file "$B")
        if [ "$_BSCF" = no ] && [ "$BH" != none ]; then
          printf '%s\n' "$BH" > "$_BSCS.tmp" 2>/dev/null && mv -f "$_BSCS.tmp" "$_BSCS" 2>/dev/null
        fi
      fi
      [ "$OM" = yes ] && OH=$(sha_file_cached "$OFF")
      [ "$NM" = yes ] && NH=$(sha_file_cached "$ON")
      [ -f "$ST" ] && SH=$(sha_file_cached "$ST")
      if [ "$BP" = yes ]; then RH=$NH; else RH=$OH; fi
    fi
    # Passive boot history monitor: record slot, boot state and SHA after each
    # Safety Check run and compare them with the previous record. Deviations
    # (pending disable but root still on, lost root, external boot image
    # change) are reported and written to the event timeline once.
    HSTAT=unknown; HDETAIL=unavailable
    if [ -n "$S" ] && [ -n "$B" ] && [ "$HT" = yes ]; then
      HST=unknown
      [ "$BP" = yes ] && HST=patched
      [ "$BP" = no ] && [ "$BM" = yes ] && HST=stock
      HOLD=""
      [ -r "$ROOT/.boot-health" ] && HOLD=$(cat "$ROOT/.boot-health" 2>/dev/null)
      HPS=unknown; HPSL=unknown; HPH=none; HPWARN=-
      if [ -n "$HOLD" ]; then
        _HR=$HOLD
        HPSL=${_HR#SLOT=}; HPSL=${HPSL%% *}
        _HR=${_HR#*STATE=}; HPS=${_HR%% *}
        _HR=${_HR#*SHA=}; HPH=${_HR%% *}
        _HR=${_HR#*TS=}; _HR=${_HR#*WARN=}; HPWARN=${_HR%% *}
      fi
      HWARN=-
      if [ "$PEND" = yes ] && [ "$HST" = patched ]; then
        HWARN=pending-root-on
      elif [ "$HPSL" = "$S" ] && [ "$HPS" = patched ] && [ "$HST" = stock ] && [ "$PEND" = no ]; then
        HWARN=root-lost
      elif [ "$HPSL" = "$S" ] && [ "$HPH" != none ] && [ "$BH" != none ] && [ "$BH" != "$HPH" ]; then
        HWARN=boot-image-changed
      fi
      if [ "$HWARN" != - ] && [ "$HWARN" != "$HPWARN" ]; then
        timeline_log health warn $HWARN slot=${S#_}
      fi
      HTS=$(date '+%s' 2>/dev/null)
      printf 'SLOT=%s STATE=%s SHA=%s TS=%s WARN=%s\n' \
        "$S" "$HST" "$BH" "$HTS" "$HWARN" > "$ROOT/.boot-health.tmp" 2>/dev/null
      mv -f "$ROOT/.boot-health.tmp" "$ROOT/.boot-health" 2>/dev/null
      if [ "$HWARN" != - ]; then
        HSTAT=warn; HDETAIL=$HWARN
      elif [ "$HPS" = unknown ]; then
        HSTAT=first; HDETAIL=baseline
      else
        HSTAT=ok; HDETAIL=stable
      fi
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
    PVAL=$(settings get secure "$PIFKEY" 2>/dev/null)
    pif_value_valid "$PVAL" && POK=yes
    if [ "$POK" = no ]; then
      PPATH=$(cat "$KBPIFPATH" 2>/dev/null)
      [ -n "$PPATH" ] && pif_valid "$PPATH" && POK=yes
    fi
    if [ "$POK" = no ]; then
      PSRC=$(kb_pif_source 2>/dev/null)
      [ -n "$PSRC" ] && pif_valid "$PSRC" && POK=yes
    fi
    CRD=no
    crdroid_detected && CRD=yes
    # One KEY=value line: WebUI bridges return only the last output line.
    _LINE="SLOT=${S:-unknown} BOOT=${B:-unknown} SLOT_OK=$SOK DEV_OK=$DOK BOOT_STATE=$BP BOOT_MAGIC=$BM OFF_MAGIC=$OM ON_MAGIC=$NM STAGED=${ST} STAGED_MAGIC=$SM PENDING=$PEND HOOK=$HOOK RECOVERY_HOOK=$OFHOOK ORS_WRITABLE=$OW ENCRYPTED=$ENC HASH_TOOL=$HT BOOT_SHA=$BH ON_SHA=$NH OFF_SHA=$OH STAGED_SHA=$SH EXPECTED=$EXPECT RESTORE_MATCH=$RM BOOT_MATCH=$BMAT BOOT_VS_STAGED=$BSM SELINUX_MODE=$SMODE SELINUX_BOOT=$SBOOT SELINUX_ARG=$SARG KB_XML_OK=$XOK KB_TARGET_OK=$TOK KB_PIF_OK=$POK CRDROID=$CRD HEALTH=$HSTAT HEALTH_DETAIL=$HDETAIL"
    cache_set doc "$_LINE" 2>/dev/null
    say "$_LINE"
}

action_play_reset() {
    play_reset || exit 1
}

action_crdroid() {
    if crdroid_detected; then say "CRDROID=yes"; else say "CRDROID=no"; fi
}

action_space() {
    # Free and total storage in MiB for /data and /sdcard, so downloads can
    # be refused before they fail on a full disk. df -P -k prints one line of
    # 1K-blocks: total, used, available. The header is skipped with tail.
    _DT=0; _DF=0; _ST=0; _SF=0
    _L=$(df -P -k /data 2>/dev/null | tail -n 1)
    if [ -n "$_L" ]; then
      _DT=$(printf '%s\n' "$_L" | awk 'NR==1{print int($2/1024)}')
      _DF=$(printf '%s\n' "$_L" | awk 'NR==1{print int($4/1024)}')
    fi
    _L=$(df -P -k /sdcard 2>/dev/null | tail -n 1)
    if [ -n "$_L" ]; then
      _ST=$(printf '%s\n' "$_L" | awk 'NR==1{print int($2/1024)}')
      _SF=$(printf '%s\n' "$_L" | awk 'NR==1{print int($4/1024)}')
    fi
    case "$_DT" in ''|*[!0-9]*) _DT=0 ;; esac
    case "$_DF" in ''|*[!0-9]*) _DF=0 ;; esac
    case "$_ST" in ''|*[!0-9]*) _ST=0 ;; esac
    case "$_SF" in ''|*[!0-9]*) _SF=0 ;; esac
    say "DATA_TOTAL_MB=$_DT DATA_FREE_MB=$_DF SD_TOTAL_MB=$_ST SD_FREE_MB=$_SF"
}

action_clear_staged() {
    lock_acquire clear_staged || { say 'ERROR=BUSY'; exit 1; }
    # Only remove the staged restore copy. A pending OrangeFox restore must
    # never be invalidated by this action.
    if [ -f /data/unencrypted/rdes-pending ]; then
      lock_release clear_staged
      say "ERROR: pending restore active"
      exit 1
    fi
    rm -f /data/unencrypted/rdes-on.img /data/cache/rdes-on.img 2>/dev/null
    timeline_log staged cleared
    lock_release clear_staged
    say "OK_CLEAR_STAGED"
}

action_dump_on() {
    OUT=$(dump_on_image) || { say "ERROR: aktives Boot-Image konnte nicht gesichert werden."; exit 1; }
    timeline_log dump saved "$OUT"
    say "OK_DUMP:$OUT"
}

action_export() {
    F=$(export_report) || { say "ERROR: Bericht konnte nicht geschrieben werden."; exit 1; }
    say "OK_EXPORT:$F"
}

action_preflash() {
    preflash_check "${2:-}" "${3:-}"
}

action_snap() {
    sysdiff_capture
}

action_sysdiff() {
    sysdiff_compare
}

action_backup_inv() {
    backup_inventory
}

action_backup_clear() {
    backup_clear
}

action_snap_clean() {
    sysdiff_clean "${2:-5}"
}

action_update_check() {
    _UVER=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -1)
    [ -n "$_UVER" ] || _UVER=unknown
    _UREL=$(curl -fLsS --connect-timeout 8 --max-time 20       "https://api.github.com/repos/zelect0r/rdes/releases/latest" 2>/dev/null       | awk '{ n=index($0,"releases/tag/"); if(n){ print substr($0,n+13) } }'       | cut -d'"' -f1 | head -1)
    if [ -z "$_UREL" ]; then
      say "UPDATE=none CURRENT=$_UVER"
      exit
    fi
    _A=${_UVER#v}; _B=${_UREL#v}
    case "$_A" in ''|*[!0-9.]*) _A= ;; esac
    case "$_B" in ''|*[!0-9.]*) _B= ;; esac
    if [ -z "$_A" ] || [ -z "$_B" ]; then
      say "UPDATE=none CURRENT=$_UVER LATEST=$_UREL"
      exit
    fi
    _NEWER=$(awk -v a="$_A" -v b="$_B" 'BEGIN{
      split(a,A,"."); split(b,B,".")
      for(i=1;i<=3;i++){ x=A[i]+0; y=B[i]+0
        if(x>y){print "b"; exit} if(x<y){print "a"; exit} }
      print "=" }')
    if [ "$_NEWER" = a ]; then _UU=yes; else _UU=no; fi
    say "UPDATE=$_UU CURRENT=$_UVER LATEST=$_UREL URL=https://github.com/zelect0r/rdes/releases/latest"
}

action_rdes_upd_list() {
    if ! rdes_upd_fetch >/dev/null 2>&1; then
      payload_fail "RDES_UPD_API_ERROR"
    fi
    rdes_upd_lines > "$RDES_UPD_LINES" || payload_fail "RDES_UPD_FAILED"
    _N=$(wc -l < "$RDES_UPD_LINES" 2>/dev/null | tr -d ' ')
    case "$_N" in ''|*[!0-9]*) _N=0 ;; esac
    _CUR=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -1)
    [ -n "$_CUR" ] || _CUR=unknown
    _J='{"releases":['
    _SEP=
    while IFS='|' read -r _V _D _SZ _U; do
      case "$_SZ" in ''|*[!0-9]*) continue ;; esac
      _J="$_J$_SEP{\"version\":\"$(_jsonesc "$_V")\",\"date\":\"$(_jsonesc "$_D")\",\"size\":$_SZ,\"url\":\"$(_jsonesc "$_U")\"}"
      _SEP=,
    done < "$RDES_UPD_LINES"
    _J="$_J],\"count\":$_N,\"current\":\"$(_jsonesc "$_CUR")\"}"
    say_json "$_J"
}

action_rdes_upd_download() {
    IDX=${2:-}; T=${3:-8}; DEST=${4:-$DIR}
    case "$IDX" in ''|*[!0-9]*) payload_fail "RDES_UPD_BAD_IDX" ;; esac
    [ -s "$RDES_UPD_LINES" ] || payload_fail "RDES_UPD_LIST_FIRST"
    _LINE=$(sed -n "${IDX}p" "$RDES_UPD_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || payload_fail "RDES_UPD_BAD_IDX"
    # Split fields with cut, never with an unquoted heredoc read: the line
    # comes from the GitHub releases metadata and could contain shell
    # metacharacters that would be expanded by heredoc interpolation.
    _V=$(printf '%s' "$_LINE" | cut -d'|' -f1)
    _D=$(printf '%s' "$_LINE" | cut -d'|' -f2)
    _SZ=$(printf '%s' "$_LINE" | cut -d'|' -f3)
    _U=$(printf '%s' "$_LINE" | cut -d'|' -f4)
    [ -n "$_V" ] && [ -n "$_U" ] || payload_fail "RDES_UPD_BAD_IDX"
    [ "$_SZ" -gt 0 ] 2>/dev/null || payload_fail "RDES_UPD_BAD_SIZE"
    ota_target "$DEST" >/dev/null 2>&1 || payload_fail "BAD_TARGET"
    case "$T" in ''|*[!0-9]*) T=8 ;; esac
    [ "$T" -ge 1 ] 2>/dev/null && [ "$T" -le 16 ] 2>/dev/null || T=8
    _V=$(ota_safe "$_V")
    [ -n "$_V" ] || payload_fail "RDES_UPD_BAD_IDX"
    _F=$(printf '%s/rdes-%s.zip' "$DEST" "$_V")
    if rdes_upd_busy; then payload_fail "RDES_UPD_BUSY"; fi
    lock_acquire rdes_upd_download || payload_fail "RDES_UPD_BUSY"
    export OTA_LOCK_NAME=rdes_upd_download
    mkdir -p "$DIR" "$DEST" 2>/dev/null || { lock_release rdes_upd_download; payload_fail "BAD_TARGET"; }
    rm -f "$ROOT/.rdes-upd-cancelled" 2>/dev/null
    export OTA_CANCEL_MARK=$ROOT/.rdes-upd-cancelled
    ( sh "$0" rdes-upd-worker "$_U" "$_F" "" "$_SZ" "$T" "$_V" ) >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$ROOT/.lock-rdes_upd_download/pid" 2>/dev/null
    say "STARTED=1 NAME=$_V SIZE=$_SZ TARGET=$_F"
}

action_rdes_upd_worker() {
    rdes_upd_worker "$2" "$3" "${4:-}" "${5:-0}" "${6:-8}" "${7:-none}" || exit 1
}

action_rdes_upd_status() {
    ota_state_out "$RDES_UPD_STATE" rdes_upd_busy
}

action_rdes_upd_verify() {
    IDX=${2:-}; DEST=${3:-$DIR}
    case "$IDX" in ''|*[!0-9]*) payload_fail "RDES_UPD_BAD_IDX" ;; esac
    [ -s "$RDES_UPD_LINES" ] || payload_fail "RDES_UPD_LIST_FIRST"
    _LINE=$(sed -n "${IDX}p" "$RDES_UPD_LINES" 2>/dev/null)
    [ -n "$_LINE" ] || payload_fail "RDES_UPD_BAD_IDX"
    _V=$(printf '%s' "$_LINE" | cut -d'|' -f1)
    _D=$(printf '%s' "$_LINE" | cut -d'|' -f2)
    _SZ=$(printf '%s' "$_LINE" | cut -d'|' -f3)
    _U=$(printf '%s' "$_LINE" | cut -d'|' -f4)
    _V=$(ota_safe "$_V")
    [ -n "$_V" ] || payload_fail "RDES_UPD_BAD_IDX"
    _F=$(printf '%s/rdes-%s.zip' "$DEST" "$_V")
    [ -f "$_F" ] || payload_fail "RDES_UPD_NOT_FOUND"
    _SZL=$(stat -c %s "$_F" 2>/dev/null)
    [ "$_SZL" = "$_SZ" ] || payload_fail "RDES_UPD_SIZE_MISMATCH"
    if [ -f "$_F.sha256" ]; then
      _H=$(sha256sum "$_F" 2>/dev/null | cut -d' ' -f1)
      _HEX=$(cut -d' ' -f1 "$_F.sha256" 2>/dev/null)
      [ -n "$_H" ] && [ "$_H" = "$_HEX" ] || payload_fail "RDES_UPD_HASH_MISMATCH"
    fi
    say "OK_VERIFY:$IDX:$_V"
}

action_rdes_upd_cancel() {
    rdes_upd_busy || payload_fail "RDES_UPD_IDLE"
    : > "$ROOT/.rdes-upd-cancelled" 2>/dev/null
    for P in "$RDES_UPD_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$RDES_UPD_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    OTA_STATE="$RDES_UPD_STATE" OTA_PARTS="$RDES_UPD_PARTS" ota_status cancelled 0 0 0 none cancelled
    rm -rf "$RDES_UPD_PARTS" 2>/dev/null
    say "CANCELLED=1"
}

action_zamr_fetch() {
    zamr_fetch
}

action_zamr_update() {
    zamr_update
}

action_zamr_clean() {
    zamr_clean
}

action_zamr_list() {
    if _V=$(cache_get zamr.list 5); then say_json "$_V"; return; fi
    zamr_list
}

action_zamr_install() {
    zamr_install "$2" "$3"
}

action_zamr_versions() {
    case "$2" in *[!0-9]*|'') _K=0 ;; *) _K=$2 ;; esac
    if [ "$_K" != 0 ]; then
      if _V=$(cache_get "zamr.v.$_K" 5); then
        printf '%s\n' "STATUS=ok JSON=$_V"
        return
      fi
    fi
    _OUT=$(zamr_vlist "$2")
    case "$_OUT" in
      STATUS=ok\ JSON=*)
        case "$2" in *[!0-9]*|'') ;; *) cache_set "zamr.v.$2" "${_OUT#STATUS=ok JSON=}" 2>/dev/null ;; esac ;;
    esac
    say "$_OUT"
}

action_zamr_status() {
    zamr_state_out
}

action_zamr_log() {
    zamr_log
}

action_zamr_worker() {
    zamr_worker "${2:-}"
}

action_modules_list() {
    if _V=$(cache_get mods 3); then say_json "$_V"; return; fi
    modules_list
}

action_module_action() {
    ACT="${2:-}"
    ID="${3:-}"
    case "$ACT" in disable|enable|remove) ;; *) ota_fail "MODULE_BAD_ACTION" ;; esac
    case "$ID" in ''|*[!A-Za-z0-9._-]*|*..*) ota_fail "MODULE_BAD_ID" ;; esac
    _MD=""
    _NID=$(printf '%s' "$ID" | tr -d '-')
    for _m in /data/adb/modules/*; do
      [ -d "$_m" ] || continue
      [ "${_m##*/}" = "$ID" ] && { _MD="$_m"; break; }
    done
    if [ -z "$_MD" ]; then
      for _m in /data/adb/modules/*; do
        [ -d "$_m" ] || continue
        [ "$(printf '%s' "${_m##*/}" | tr -d '-')" = "$_NID" ] || continue
        _MD="$_m"
        break
      done
    fi
    [ -n "$_MD" ] || ota_fail "MODULE_NOT_FOUND"
    case "$ACT" in
      disable)
        [ -f "$_MD/disable" ] && ota_fail "MODULE_ALREADY_DISABLED"
        : > "$_MD/disable" 2>/dev/null || ota_fail "MODULE_MODIFY_FAILED"
        ;;
      enable)
        [ -f "$_MD/disable" ] || ota_fail "MODULE_NOT_DISABLED"
        rm -f "$_MD/disable" 2>/dev/null
        ;;
      remove)
        [ "${_MD##*/}" = rdes ] && ota_fail "MODULE_SELF_REMOVE"
        rm -rf "$_MD" 2>/dev/null
        ;;
    esac
    case "$ACT" in
      disable|enable) [ -d "$_MD" ] || ota_fail "MODULE_MODIFY_FAILED" ;;
      remove) [ -e "$_MD" ] && ota_fail "MODULE_REMOVE_FAILED" ;;
    esac
    echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) $ACT: $ID" >> "$ZAMR_LOG" 2>/dev/null
    rm -f "$ROOT/.cache/mods" 2>/dev/null
    say "OK_MODULE_$ACT"
}

action_zamr_updates() {
    if _V=$(cache_get zamr.upd 15); then say_json "$_V"; return; fi
    zamr_updates
}

action_zamr_info() {
    zamr_info "$2"
}

action_mirrors() {
    mirrors_action "$2" "$3" "$4" "$5" "$6" "$7" "$8"
}

action_keybox_import() {
    if KBMSG=$(kb_import 2>&1); then
      timeline_log keybox imported
      if crdroid_detected; then say "$KBMSG"; else say "$KBMSG WARN: CRDROID=no"; fi
    else
      say "$KBMSG"
      exit 1
    fi
}

action_keybox_restore() {
    if [ ! -f "$KBSTATE" ]; then say 'OK: keine Keybox-Import vorhanden.'; exit 0; fi
    kb_restore || exit 1
    timeline_log keybox restored
}

action_payload_src() {
    if _V=$(cache_get src.payload 2); then say "$_V"; return; fi
    _V="SOURCES=$(payload_sources)"
    cache_set src.payload "$_V" 2>/dev/null
    say "$_V"
}

action_payload_list() {
    [ -n "$2" ] || payload_fail "SOURCE_MISSING"
    # Resolve under the dump lock so a concurrent list/dump cannot interleave
    # writes into the shared payload cache; the read-only list itself runs
    # outside the lock.
    lock_acquire payload_dump || payload_fail "BUSY"
    P=$(payload_resolve "$2") || { lock_release payload_dump; payload_fail "SOURCE_INVALID"; }
    lock_release payload_dump
    OUT=$("$PD" list "$P" 2>&1) || payload_fail "$(printf '%s\n' "$OUT" | tail -n 1)"
    NAMES=$(printf '%s\n' "$OUT" | sed -n 's/^PARTITION=//p' | paste -sd, -)
    COUNT=$(printf '%s\n' "$OUT" | sed -n 's/^PARTITIONS=//p')
    [ -n "$NAMES" ] || payload_fail "NO_PARTITIONS"
    _LIST=$(printf '%s\n' "$NAMES" | awk -F, '{
      for (i=1;i<=NF;i++) if ($i != "") {
        if (c++) printf ","
        printf "\"%s\"", $i
      }
    }')
    say_json "{\"count\":$COUNT,\"partitions\":[$_LIST]}"
}

action_ota_worker() {
    ota_worker "$2" "$3" "$4" "$5" "$6" "$7" || exit 1
}

action_ota_fetch_worker() {
    ota_fetch_worker "$2" "$3" || exit 1
}

action_ota_status() {
    ota_state_out "$OTA_STATE" ota_busy
}

action_ota_device() {
    D=$(ota_device 2>/dev/null) || D=
    say "DEVICE=${D:-none}"
}

action_ota_devices() {
    if [ ! -s "$OTA_DEVICES" ] || [ -n "$(find "$OTA_DEVICES" -mmin +1440 2>/dev/null)" ]; then
      ota_devices_fetch || ota_fail "OTA_DEVICES_FAILED"
    fi
    [ -s "$OTA_DEVICES" ] || ota_fail "OTA_ENCODE_FAILED"
    D=$(ota_device 2>/dev/null) || D=none
    _NAMES=$(awk '
      /"name"[[:space:]]*:[[:space:]]*"/ {
        n=$0; sub(/.*"name"[[:space:]]*:[[:space:]]*"/,"",n); sub(/".*/,"",n)
        if (n ~ /\.json$/ && n != "") print n
      }' "$OTA_DEVICES")
    _N=$(printf '%s\n' "$_NAMES" | grep -c . 2>/dev/null) || _N=0
    _LIST=$(printf '%s\n' "$_NAMES" | awk '{ if (c++) printf ","; printf "{\"name\":\"%s\"}", $0 }')
    _J='{"count":'$_N',"list":['$_LIST'],"current":"'$(_jsonesc "$D")'","channel":"'$(_jsonesc "$(ota_channel)")'"}'
    say_json "$_J"
}

action_ota_branches() {
    _J='{"current":"'$(_jsonesc "$(ota_channel)")'","branches":['
    _SEP=
    case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
    for B in $(ota_branches); do
      [ -n "$B" ] || continue
      _J="$_J$_SEP\"$(_jsonesc "$B")\""
      _SEP=,
    done
    [ "$_NOGLOB" = on ] || set +f
    _J="$_J]}"
    say_json "$_J"
}

action_ota_fetch_start() {
    DEV="$2"
    WANT="$3"
    if ota_fetch_busy "$OTA_FETCH_STATE"; then ota_fail "OTA_FETCH_BUSY"; fi
    lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"
    # Fresh-cache shortcut: reuse an unchanged cache younger than 3 hours, so
    # re-opening the panel does not repeat the whole network round trip. The
    # selection marker must match exactly; any other device or version refetches.
    if [ -s "$OTA_CACHE" ] && [ -f "$OTA_SELECTED" ] && [ -f "$OTA_BRANCH_SEL" ]; then
      _SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
      _CUR=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
      _MT=$(stat -c %Y "$OTA_CACHE" 2>/dev/null); case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
      _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
      if [ "$_SEL" = "$DEV" ] && [ "${_CUR:-}" = "${WANT:-}" ] && \
         [ "$_MT" -gt 0 ] && [ "$_NOW" -gt 0 ] && \
         [ "${4:-}" != 1 ] && \
         [ $((_NOW - _MT)) -lt 10800 ]; then
        # Reject a cache that holds no builds (e.g. aborted fetch); only a
        # non-empty cache is reusable.
        _CNT=$(ota_count)
        case "$_CNT" in ''|*[!0-9]*) _CNT=0 ;; esac
        if [ "$_CNT" -gt 0 ]; then
          printf 'STATE=done PCT=100 DETAIL=cached PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
          mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
          lock_release ota_fetch
          say "STARTED=1"
          return
        fi
        rm -f "$OTA_CACHE" 2>/dev/null
      fi
    fi
    # Publish running before spawning so a poller never sees a gap where the
    # state file is missing/empty; the worker PID is written over it atomically.
    command -v setsid >/dev/null 2>&1 || { lock_release ota_fetch; ota_fail "NO_SETSID"; }
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
    setsid sh "$0" ota-fetch-worker "$DEV" "$WANT" </dev/null >/dev/null 2>&1 &
    _WP=$!
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$_WP" > "$OTA_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$OTA_FETCH_STATE.tmp" "$OTA_FETCH_STATE" 2>/dev/null
    lock_release ota_fetch
    say "STARTED=1"
}

action_ota_fetch_status() {
    say "$(ota_fetch_state "$OTA_FETCH_STATE")"
}

action_ota_list() {
    DEV="$2"
    WANT="$3"
    if [ -n "$DEV" ]; then
      SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
      CUR=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$OTA_CACHE" ]; then
        ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"
        ota_fetch "$DEV" "$WANT" || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release ota_fetch
      fi
    elif [ ! -f "$OTA_CACHE" ]; then
      ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
      lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"
      ota_fetch || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }
      lock_release ota_fetch
    fi
    C=$(ota_count) || ota_fail "OTA_EMPTY"
    [ "${C:-0}" -gt 0 ] || ota_fail "OTA_EMPTY"
    SEL=$(cat "$OTA_SELECTED" 2>/dev/null)
    FILTER=$(cat "$OTA_BRANCH_SEL" 2>/dev/null)
    say_ota_list "$OTA_CACHE" "$C" "${SEL:-none}" "$(ota_channel)" "${FILTER:-all}"
}

action_ota_download() {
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
        ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"
        ota_fetch "$DEV" "$WANT" || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release ota_fetch
      fi
    else
      [ -f "$OTA_CACHE" ] || { ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"; lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"; ota_fetch || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }; lock_release ota_fetch; }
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
    [ "$Z" -gt 0 ] 2>/dev/null || ota_fail "OTA_BAD_ENTRY"
    ota_busy && ota_fail "OTA_BUSY"
    lock_acquire ota_download || ota_fail "OTA_BUSY"
    export OTA_LOCK_NAME=ota_download
    rm -f "$ROOT/.ota-cancelled" 2>/dev/null
    mkdir -p "$DEST" "$DIR" "$OTA_PARTS" || { lock_release ota_download; ota_fail "DIR_FAILED"; }
    rm -rf "$OTA_PARTS" 2>/dev/null
    mkdir -p "$OTA_PARTS" || { lock_release ota_download; ota_fail "DIR_FAILED"; }
    ota_status running 0 0 "$Z" "$F" starting || { lock_release ota_download; ota_fail "DIR_FAILED"; }
    IDX="${7:-0}"
    case "$IDX" in ''|*[!0-9]*) lock_release ota_download; ota_fail "BAD_MIRROR" ;; esac
    MR=$(ota_mirror_pick_cached "$U" "$IDX")
    [ -n "$MR" ] || { lock_release ota_download; ota_fail "BAD_MIRROR"; }
    if [ "$MR" != "$U" ]; then OTA_MIRROR=$MR; export OTA_MIRROR; fi
    command -v setsid >/dev/null 2>&1 || { lock_release ota_download; ota_fail "NO_SETSID"; }
    setsid sh "$0" ota-worker "$U" "$DEST/$F" "$H" "$Z" "$T" "$F" \
      </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$ROOT/.lock-ota_download/pid" 2>/dev/null
    say "STARTED=1 NAME=$F SIZE=$Z THREADS=$T FILE=$DEST/$F"
}

action_ota_verify() {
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
        ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"
        ota_fetch "$DEV" "$WANT" || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release ota_fetch
      fi
    else
      [ -f "$OTA_CACHE" ] || { ota_fetch_busy "$OTA_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"; lock_acquire ota_fetch || ota_fail "OTA_FETCH_BUSY"; ota_fetch || { lock_release ota_fetch; ota_fail "OTA_FETCH_FAILED"; }; lock_release ota_fetch; }
    fi
    C=$(ota_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    verify_entry "$(ota_str "$E" filename)" "$(ota_str "$E" sha256)" \
      "$(ota_num "$E" size)" "$DEST"
}

action_ota_cancel() {
    ota_busy || ota_fail "OTA_IDLE"
    : > "$ROOT/.ota-cancelled" 2>/dev/null
    for P in "$OTA_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$OTA_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    ota_status cancelled 0 0 0 none cancelled
    rm -rf "$OTA_PARTS" 2>/dev/null
    say "CANCELLED=1"
}

action_los_worker() {
    los_worker "$2" "$3" "$4" "$5" "$6" "$7" || exit 1
}

action_los_fetch_worker() {
    los_fetch_worker "$2" "$3" || exit 1
}

action_los_status() {
    ota_state_out "$LOS_STATE" los_busy
}

action_los_devices() {
    D=$(los_device 2>/dev/null) || D=none
    _VERS=$(los_versions)
    _J='{"versions":['
    _SEP=
    for V in $_VERS; do
      [ -n "$V" ] || continue
      _J="$_J$_SEP\"$(_jsonesc "$V")\""
      _SEP=,
    done
    _J="$_J],\"current\":\"$(_jsonesc "$D")\"}"
    say_json "$_J"
}

action_los_device_list() {
    VER="$2"
    [ -n "$VER" ] || VER=$(los_versions | head -1)
    DEVICES=$(los_devices_for "$VER" | paste -sd, -)
    D=$(los_device 2>/dev/null) || D=none
    _JA=$(printf '%s\n' "$DEVICES" | tr ',' '\n' | awk '
      { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); if ($0 != "") { printf "%s\"%s\"", sep, $0; sep = "," } }
    ')
    say_json "{\"version\":\"$(_jsonesc "$VER")\",\"current\":\"$(_jsonesc "$D")\",\"devices\":[$_JA]}"
}

action_los_fetch_start() {
    DEV="$2"
    WANT="$3"
    if ota_fetch_busy "$LOS_FETCH_STATE"; then ota_fail "OTA_FETCH_BUSY"; fi
    lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"
    command -v setsid >/dev/null 2>&1 || { lock_release los_fetch; ota_fail "NO_SETSID"; }
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
    setsid sh "$0" los-fetch-worker "$DEV" "$WANT" </dev/null >/dev/null 2>&1 &
    _WP=$!
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$_WP" > "$LOS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$LOS_FETCH_STATE.tmp" "$LOS_FETCH_STATE" 2>/dev/null
    lock_release los_fetch
    say "STARTED=1"
}

action_los_fetch_status() {
    say "$(ota_fetch_state "$LOS_FETCH_STATE")"
}

action_los_list() {
    DEV="$2"
    WANT="$3"
    if [ -n "$DEV" ]; then
      SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
      CUR=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
      if [ "$SEL" != "$DEV" ] || [ "${CUR:-}" != "${WANT:-}" ] || [ ! -f "$LOS_CACHE" ]; then
        ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"
        los_fetch "$DEV" "$WANT" || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release los_fetch
      fi
    elif [ ! -f "$LOS_CACHE" ]; then
      ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
      lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"
      los_fetch || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }
      lock_release los_fetch
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "${C:-0}" -gt 0 ] || ota_fail "OTA_EMPTY"
    SEL=$(cat "$LOS_SELECTED" 2>/dev/null)
    FILTER=$(cat "$LOS_BRANCH_SEL" 2>/dev/null)
    say_ota_list "$LOS_CACHE" "$C" "${SEL:-none}" LineageOS "${FILTER:-all}"
}

action_los_download() {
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
        ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"
        los_fetch "$DEV" "$WANT" || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release los_fetch
      fi
    else
      ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
      [ -f "$LOS_CACHE" ] || { lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"; los_fetch || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }; lock_release los_fetch; }
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    F=$(los_str "$E" filename)
    U=$(los_str "$E" download)
    H=$(los_str "$E" sha256)
    Z=$(los_num "$E" size)
    [ -n "$F" ] && [ -n "$U" ] && [ -n "$H" ] && [ -n "$Z" ] || ota_fail "OTA_BAD_ENTRY"
    [ "$Z" -gt 0 ] 2>/dev/null || ota_fail "OTA_BAD_ENTRY"
    F=$(ota_safe "${F##*/}")
    [ -n "$F" ] || ota_fail "OTA_BAD_ENTRY"
    los_busy && ota_fail "OTA_BUSY"
    lock_acquire los_download || ota_fail "OTA_BUSY"
    export OTA_LOCK_NAME=los_download
    mkdir -p "$DEST" "$DIR" "$LOS_PARTS" || { lock_release los_download; ota_fail "DIR_FAILED"; }
    rm -rf "$LOS_PARTS" 2>/dev/null
    mkdir -p "$LOS_PARTS" || { lock_release los_download; ota_fail "DIR_FAILED"; }
    rm -f "$ROOT/.los-cancelled" 2>/dev/null
    export OTA_CANCEL_MARK=$ROOT/.los-cancelled
    los_status running 0 0 "$Z" "$F" starting || { lock_release los_download; ota_fail "DIR_FAILED"; }
    IDX="${7:-0}"
    case "$IDX" in ''|*[!0-9]*) lock_release los_download; ota_fail "BAD_MIRROR" ;; esac
    MR=$(ota_mirror_pick_cached "$U" "$IDX")
    [ -n "$MR" ] || { lock_release los_download; ota_fail "BAD_MIRROR"; }
    if [ "$MR" != "$U" ]; then OTA_MIRROR=$MR; export OTA_MIRROR; fi
    command -v setsid >/dev/null 2>&1 || { lock_release los_download; ota_fail "NO_SETSID"; }
    setsid sh "$0" los-worker "$U" "$DEST/$F" "$H" "$Z" "$T" "$F" \
      </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$ROOT/.lock-los_download/pid" 2>/dev/null
    say "STARTED=1 NAME=$F SIZE=$Z THREADS=$T FILE=$DEST/$F"
}

action_los_verify() {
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
        ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
        lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"
        los_fetch "$DEV" "$WANT" || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }
        lock_release los_fetch
      fi
    else
      ota_fetch_busy "$LOS_FETCH_STATE" && ota_fail "OTA_FETCH_BUSY"
      [ -f "$LOS_CACHE" ] || { lock_acquire los_fetch || ota_fail "OTA_FETCH_BUSY"; los_fetch || { lock_release los_fetch; ota_fail "OTA_FETCH_FAILED"; }; lock_release los_fetch; }
    fi
    C=$(los_count) || ota_fail "OTA_EMPTY"
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    verify_entry "$(los_str "$E" filename)" "$(los_str "$E" sha256)" \
      "$(los_num "$E" size)" "$DEST"
}

action_los_cancel() {
    los_busy || ota_fail "OTA_IDLE"
    : > "$ROOT/.los-cancelled" 2>/dev/null
    for P in "$LOS_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$LOS_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    los_status cancelled 0 0 0 none cancelled
    rm -rf "$LOS_PARTS" 2>/dev/null
    say "CANCELLED=1"
}

payload_dump_busy() {
  [ -f "$ROOT/.payload-dump-status" ] || return 1
  grep -q 'STATE=running' "$ROOT/.payload-dump-status" || return 1
  _P=$(sed -n 's/.*PID=\([0-9]*\).*/\1/p' "$ROOT/.payload-dump-status")
  case "$_P" in ''|0) return 1 ;; esac
  kill -0 "$_P" 2>/dev/null
}

payload_dump_status_out() {
  [ -f "$ROOT/.payload-dump-status" ] || { say 'STATE=idle'; return; }
  if payload_dump_busy; then
    cat "$ROOT/.payload-dump-status"
    return
  fi
  _MT=$(stat -c %Y "$ROOT/.payload-dump-status" 2>/dev/null)
  case "$_MT" in ''|*[!0-9]*) _MT=0 ;; esac
  _NOW=$(date '+%s' 2>/dev/null); case "$_NOW" in ''|*[!0-9]*) _NOW=0 ;; esac
  if grep -q 'STATE=running' "$ROOT/.payload-dump-status" &&
     [ $((_NOW - _MT)) -gt 20 ]; then
    say 'STATE=failed PCT=0 DETAIL=INTERRUPTED'
  else
    cat "$ROOT/.payload-dump-status"
  fi
}

# Atomically publish a payload-dump status line (tmp+mv, like ota_status).
pd_status() {
  printf '%s\n' "$*" > "$ROOT/.payload-dump-status.tmp" 2>/dev/null \
    && mv -f "$ROOT/.payload-dump-status.tmp" "$ROOT/.payload-dump-status" 2>/dev/null
}

action_payload_dump() {
    [ -n "$2" ] || payload_fail "SOURCE_MISSING"
    [ -n "$3" ] || payload_fail "SELECTION_MISSING"
    SEL="$3"
    case "$SEL" in *[!A-Za-z0-9.,_-]*) payload_fail "BAD_SELECTION" ;; esac
    DEST=$(ota_target "$4") || payload_fail "BAD_TARGET"
    mkdir -p "$DEST" 2>/dev/null || payload_fail "DIR_FAILED"
    # Resolve inside the lock so two overlapping dumps cannot interleave writes
    # into the shared payload cache.
    lock_acquire payload_dump || payload_fail "BUSY"
    P=$(payload_resolve "$2") || { lock_release payload_dump; payload_fail "SOURCE_INVALID"; }
    _W="$ROOT/payload-dump-work"
    mkdir -p "$_W" 2>/dev/null || { lock_release payload_dump; payload_fail "WORK_FAILED"; }
    printf '%s\n' "$P" "$DEST" "$SEL" > "$_W/job" 2>/dev/null || {
      lock_release payload_dump; payload_fail "WORK_FAILED"; }
    pd_status STATE=running PCT=0 DETAIL=starting PID=$$
    setsid sh "$0" payload-dump-worker "$_W/job" >/dev/null 2>&1 &
    _WPID=$!
    # Only refresh the PID if the worker has not already published a final
    # state (skip/mini-dump); otherwise the parent would overwrite it.
    if grep -q '^STATE=running' "$ROOT/.payload-dump-status" 2>/dev/null; then
      pd_status STATE=running PCT=0 DETAIL=starting PID=$_WPID
    fi
    [ -d "$ROOT/.lock-payload_dump" ] && printf '%s\n' "$_WPID" \
      > "$ROOT/.lock-payload_dump/pid" 2>/dev/null
    say "STARTED=1"
}

frac_sleep() { sleep 0.2 2>/dev/null || sleep 1; }

action_payload_dump_worker() {
    JOB="${2:-}"
    [ -n "$JOB" ] || exit 0
    { read -r P; read -r DEST; read -r SEL; } < "$JOB" 2>/dev/null
    [ -n "$P" ] && [ -n "$DEST" ] && [ -n "$SEL" ] || {
      printf 'STATE=failed PCT=0 DETAIL=badjob PID=%s\n' "$$" \
        > "$ROOT/.payload-dump-status"
      # Only remove the lock when we own it or its recorded PID is dead; never
      # delete a foreign live lock.
      _OP=$(cat "$ROOT/.lock-payload_dump/pid" 2>/dev/null)
      case "$_OP" in ''|*[!0-9]*) _OP=0 ;; esac
      { [ "$_OP" = "$$" ] || ! kill -0 "$_OP" 2>/dev/null; } \
        && rm -rf "$ROOT/.lock-payload_dump" 2>/dev/null
      exit 0; }
    # Take over the dump lock so a second dump cannot start while this worker lives.
    # Only take over once the current owner is gone (the parent exits right after
    # spawning); a live foreign owner means another dump is still running.
    _OPID=$(cat "$ROOT/.lock-payload_dump/pid" 2>/dev/null)
    case "$_OPID" in ''|*[!0-9]*) _OPID=0 ;; esac
    _I=0
    while [ "$_OPID" -gt 0 ] && [ "$_OPID" != "$$" ] && kill -0 "$_OPID" 2>/dev/null; do
      _I=$((_I + 1))
      if [ "$_I" -ge 50 ]; then
        # The owner never went away; leave its status untouched (it is still
        # running) and exit quietly without publishing a failed state.
        exit 0
      fi
      sleep 0.2 2>/dev/null || sleep 1
    done
    printf '%s\n' "$$" > "$ROOT/.lock-payload_dump/pid" 2>/dev/null
    NAMES=$(printf '%s' "$SEL" | tr ',' '\n' | grep -c .)
    case "$NAMES" in ''|0)
      pd_status STATE=done PCT=100 DETAIL=skipped PID=$$
      rm -rf "$ROOT/payload-dump-work"
      lock_release payload_dump
      exit 0 ;;
    esac
    I=0
    BAD=0
    GOT=0
    FILES=
    for N in $(printf '%s\n' "$SEL" | tr ',' '\n'); do
      [ -n "$N" ] || continue
      I=$((I + 1))
      PCT=$((I * 100 / NAMES))
      PCTF="$ROOT/.payload-dump-pct"
      : > "$PCTF"
      "$PD" dump "$P" "$DEST" "$N" > "$PCTF.out" 2> "$PCTF" &
      DPID=$!
      TOTAL=0
      while kill -0 "$DPID" 2>/dev/null; do
        _L=$(tail -n 1 "$PCTF" 2>/dev/null)
        case "$_L" in
          IMAGE_SIZE=*)
            T=${_L#IMAGE_SIZE=}; T=${T##*:}
            case "$T" in ''|*[!0-9]*) ;; *) TOTAL=$T ;; esac ;;
          PCT=*)
            Q=${_L#PCT=}; Q=${Q##*:}
            case "$Q" in ''|*[!0-9]*) Q=0 ;; esac
            [ "$Q" -gt 100 ] 2>/dev/null && Q=100
            G=0
            case "$TOTAL" in ''|*[!0-9]*) ;; *) G=$((TOTAL * Q / 100)) ;; esac
            CP=$(((I - 1) * 100 / NAMES + Q * 100 / NAMES / 100))
            pd_status STATE=running PCT=$CP GOT=$G TOTAL=$TOTAL NAME=$N DETAIL=$N PID=$$
            ;;
        esac
        frac_sleep
      done
      wait "$DPID" || { BAD=$((BAD + 1)); continue; }
      OUT=$(cat "$PCTF.out" 2>/dev/null)
      rm -f "$PCTF" "$PCTF.out" 2>/dev/null
      pd_status STATE=running PCT=$PCT GOT=$GOT TOTAL=$TOTAL NAME=$N DETAIL=verifying PID=$$
      H=$(printf '%s\n' "$OUT" | sed -n 's/^EXPECTED=//p')
      if [ -n "$H" ]; then
        H=${H#*:}
        F="$DEST/$N.img"
        if [ -f "$F" ] && [ "$(hash_file "$F")" = "$H" ]; then
          FILES="$FILES $N.img"
        else
          BAD=$((BAD + 1))
        fi
      else
        F="$DEST/$N.img"
        # Without an EXPECTED hash the dump must still have produced a real,
        # non-empty image; otherwise the dump silently failed.
        if [ -f "$F" ] && [ -s "$F" ]; then
          FILES="$FILES $N.img"
        else
          BAD=$((BAD + 1))
        fi
      fi
      SZ=0
      if [ -f "$F" ]; then SZ=$(stat -c '%s' "$F" 2>/dev/null); fi
      case "$SZ" in ''|*[!0-9]*) SZ=0 ;; esac
      GOT=$((GOT + SZ))
      [ "$PCT" -gt 0 ] 2>/dev/null || PCT=1
      TOT=$((GOT * 100 / PCT))
      pd_status STATE=running PCT=$PCT GOT=$GOT TOTAL=$TOT NAME=$N DETAIL=$N PID=$$
    done
    if [ "$BAD" = 0 ]; then payload_cache_clear; fi
    printf 'DUMPED=%s BAD=%s TARGET=%s FILES=%s\n' \
      "$I" "$BAD" "$DEST" "$FILES" > "$ROOT/payload-dump-work/result" 2>/dev/null
    if [ "$BAD" = 0 ]; then
      pd_status STATE=done PCT=100 DETAIL=ok PID=$$
    else
      pd_status STATE=failed PCT=$PCT DETAIL=bad PID=$$
    fi
    lock_release payload_dump
}

action_payload_dump_status() {
    payload_dump_status_out
}

action_payload_dump_result() {
    [ -f "$ROOT/payload-dump-work/result" ] || payload_fail "NO_RESULT"
    tr -d '\n\r' < "$ROOT/payload-dump-work/result"
    printf '\n'
}

action_gapps_info() {
    _J='{"device":"'$(_jsonesc "$(gapps_device 2>/dev/null || printf unknown)")'","version":"'$(_jsonesc "$(gapps_android 2>/dev/null || printf unknown)")'","arch":"'$(_jsonesc "$(gapps_arch)")'","abi":"'$(_jsonesc "$(gapps_abi)")'","rom":"'$(_jsonesc "$(gapps_rom 2>/dev/null | tr ' ' '_')")'"}'
    say_json "$_J"
}

action_gapps_versions() {
    gapps_versions "${2:-mindthegapps}" "${3:-$(gapps_arch)}" || ota_fail "GAPPS_VERSIONS_FAILED"
}

action_gapps_releases() {
    VENDOR="${2:-nikgapps}"
    V="${3:-$(gapps_android)}"
    case "$VENDOR" in
      nikgapps) R=$(gapps_nik_releases "$V" 2>/dev/null) || R= ;;
      mindthegapps) R=$(gapps_mind_releases_fetch "$V" "$(gapps_arch)" 2>/dev/null | cut -f1) || R= ;;
      *) R= ;;
    esac
    [ -n "$R" ] || ota_fail "GAPPS_RELEASES_FAILED"
    say "RELEASES=$(printf '%s' "$R" | tr '\n' ',' | sed 's/,$//')"
}

action_gapps_fetch_worker() {
    gapps_fetch_worker "${2:-mindthegapps}" "$3" "$4" "$5"
}

action_gapps_fetch_start() {
    VENDOR="${2:-mindthegapps}"
    V="${3:-$(gapps_android)}"
    A="${4:-$(gapps_arch)}"
    REL="$5"
    mkdir -p "$DIR" 2>/dev/null || ota_fail "DIR_FAILED"
    ota_fetch_busy "$GAPPS_FETCH_STATE" && ota_fail "GAPPS_FETCH_BUSY"
    lock_acquire gapps_fetch || ota_fail "GAPPS_FETCH_BUSY"
    command -v setsid >/dev/null 2>&1 || { lock_release gapps_fetch; ota_fail "NO_SETSID"; }
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$$" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
    setsid sh "$0" gapps-fetch-worker "$VENDOR" "$V" "$A" "$REL" \
      </dev/null >/dev/null 2>&1 &
    _WP=$!
    printf 'STATE=running PCT=0 DETAIL=starting PID=%s\n' "$_WP" > "$GAPPS_FETCH_STATE.tmp" 2>/dev/null
    mv -f "$GAPPS_FETCH_STATE.tmp" "$GAPPS_FETCH_STATE" 2>/dev/null
    lock_release gapps_fetch
    say "STARTED=1"
}

action_gapps_fetch_status() {
    say "$(ota_fetch_state "$GAPPS_FETCH_STATE")"
}

action_gapps_list() {
    VENDOR="${2:-mindthegapps}"
    V="${3:-$(gapps_android)}"
    A="${4:-$(gapps_arch)}"
    REL="$5"
    ota_fetch_busy "$GAPPS_FETCH_STATE" && ota_fail "GAPPS_FETCH_BUSY"
    lock_acquire gapps_fetch || ota_fail "GAPPS_FETCH_BUSY"
    gapps_ensure "$VENDOR" "$V" "$A" "$REL" || { lock_release gapps_fetch; ota_fail "GAPPS_FETCH_FAILED"; }
    lock_release gapps_fetch
    C=$(gapps_count) || ota_fail "GAPPS_EMPTY"
    [ "${C:-0}" -gt 0 ] || ota_fail "GAPPS_EMPTY"
    say_json "$(gapps_json)"
}

action_gapps_download() {
    E="${2:-1}"
    T="${3:-4}"
    DEST=$(ota_target "$4") || ota_fail "BAD_TARGET"
    VENDOR="${5:-mindthegapps}"
    V="${6:-$(gapps_android)}"
    A="${7:-$(gapps_arch)}"
    REL="$8"
    IDX="${9:-0}"
    case "$T" in ''|*[!0-9]*) ota_fail "BAD_THREADS" ;; esac
    [ "$T" -ge 1 ] && [ "$T" -le 16 ] || ota_fail "BAD_THREADS"
    ota_fetch_busy "$GAPPS_FETCH_STATE" && ota_fail "GAPPS_FETCH_BUSY"
    lock_acquire gapps_fetch || ota_fail "GAPPS_FETCH_BUSY"
    gapps_ensure "$VENDOR" "$V" "$A" "$REL" || { lock_release gapps_fetch; ota_fail "GAPPS_FETCH_FAILED"; }
    lock_release gapps_fetch
    C=$(gapps_count) || ota_fail "GAPPS_EMPTY"
    case "$E" in ''|*[!0-9]*) ota_fail "BAD_ENTRY" ;; esac
    [ "$E" -le "${C:-0}" ] || ota_fail "BAD_ENTRY"
    _LINE=$(sed -n "${E}p" "$GAPPS_VARIANTS" 2>/dev/null)
    # Tab split with globbing disabled so URLs are taken verbatim.
    _OLDIFS=$IFS
    IFS="$(printf '\t')"
    case $- in *f*) _NOGLOB=on ;; *) _NOGLOB=off; set -f ;; esac
    set -- $_LINE
    [ "$_NOGLOB" = on ] || set +f
    IFS=$_OLDIFS
    F="${4:-}"
    H="${5:-}"
    [ "$H" = "-" ] && H=
    Z="${6:-}"
    U="${7:-}"
    [ -n "$F" ] && [ -n "$U" ] && [ -n "$Z" ] || ota_fail "GAPPS_BAD_ENTRY"
    [ "$Z" -gt 0 ] 2>/dev/null || ota_fail "GAPPS_BAD_ENTRY"
    F=$(ota_safe "${F##*/}")
    [ -n "$F" ] || ota_fail "GAPPS_BAD_ENTRY"
    gapps_busy && ota_fail "OTA_BUSY"
    lock_acquire gapps_download || ota_fail "OTA_BUSY"
    export OTA_LOCK_NAME=gapps_download
    mkdir -p "$DEST" "$DIR" "$GAPPS_PARTS" || { lock_release gapps_download; ota_fail "DIR_FAILED"; }
    rm -rf "$GAPPS_PARTS" 2>/dev/null
    mkdir -p "$GAPPS_PARTS" || { lock_release gapps_download; ota_fail "DIR_FAILED"; }
    rm -f "$ROOT/.gapps-cancelled" 2>/dev/null
    export OTA_CANCEL_MARK=$ROOT/.gapps-cancelled
    OTA_STATE="$GAPPS_STATE" OTA_PARTS="$GAPPS_PARTS" \
      ota_status running 0 0 "$Z" "$F" starting || { lock_release gapps_download; ota_fail "DIR_FAILED"; }
    case "$IDX" in ''|*[!0-9]*) lock_release gapps_download; ota_fail "BAD_MIRROR" ;; esac
    MR=$(ota_mirror_pick_cached "$U" "$IDX")
    [ -n "$MR" ] || { lock_release gapps_download; ota_fail "BAD_MIRROR"; }
    if [ "$MR" != "$U" ]; then OTA_MIRROR=$MR; export OTA_MIRROR; fi
    command -v setsid >/dev/null 2>&1 || { lock_release gapps_download; ota_fail "NO_SETSID"; }
    setsid sh "$0" gapps-worker "$U" "$DEST/$F" "$H" "$Z" "$T" "$F" \
      </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$ROOT/.lock-gapps_download/pid" 2>/dev/null
    say "STARTED=1 NAME=$F SIZE=$Z THREADS=$T FILE=$DEST/$F"
}

action_gapps_verify() {
    E="${2:-1}"
    DEST=$(ota_target "$3") || ota_fail "BAD_TARGET"
    VENDOR="${4:-mindthegapps}"
    V="${5:-$(gapps_android)}"
    A="${6:-$(gapps_arch)}"
    REL="$7"
    ota_fetch_busy "$GAPPS_FETCH_STATE" && ota_fail "GAPPS_FETCH_BUSY"
    lock_acquire gapps_fetch || ota_fail "GAPPS_FETCH_BUSY"
    gapps_ensure "$VENDOR" "$V" "$A" "$REL" || { lock_release gapps_fetch; ota_fail "GAPPS_FETCH_FAILED"; }
    lock_release gapps_fetch
    gapps_verify "$E" "$DEST"
}

action_gapps_status() {
    say "$(gapps_status_out)"
}

action_gapps_cancel() {
    gapps_busy || ota_fail "OTA_IDLE"
    : > "$ROOT/.gapps-cancelled" 2>/dev/null
    for P in "$GAPPS_PARTS"/pid.*; do
      [ -f "$P" ] && kill -TERM "$(cat "$P" 2>/dev/null)" 2>/dev/null
    done
    kill -TERM "$(cat "$GAPPS_PARTS/worker.pid" 2>/dev/null)" 2>/dev/null
    OTA_STATE="$GAPPS_STATE" OTA_PARTS="$GAPPS_PARTS" \
      ota_status cancelled 0 0 0 none cancelled
    rm -rf "$GAPPS_PARTS" 2>/dev/null
    say "CANCELLED=1"
}

action_gapps_worker() {
    gapps_worker "$2" "$3" "$4" "$5" "$6" "$7"
}

action_recovery_src() {
    if _V=$(cache_get src.recovery 2); then say "$_V"; return; fi
    S=$(slot)
    [ -n "$S" ] || S=
    _RL=$(sysupd_recovery_list)
    _RT=$(sysupd_recovery_list "" types)
    _V="SLOT=${S:-unknown} SOURCES=${_RL%|} TYPES=${_RT%|}"
    cache_set src.recovery "$_V" 2>/dev/null
    say "$_V"
}

action_recovery_reflash() {
    lock_acquire recovery_flash || payload_fail "BUSY"
    trap 'lock_release recovery_flash' EXIT
    S=$(slot)
    [ -n "$S" ] || payload_fail "NO_SLOT"
    S=${S#_}
    case "$S" in a|b) ;; *) payload_fail "NO_SLOT" ;; esac
    B=/dev/block/by-name/recovery_$S
    [ -e "$B" ] || payload_fail "RECOVERY_DEVICE_MISSING"
    SRC=${2:-}
    [ -n "$SRC" ] || payload_fail "RECOVERY_SOURCE_MISSING"
    recovery_src_ok "$SRC" || payload_fail "RECOVERY_BAD_TARGET"
    # A slot-named backup must match the active slot.
    case "${SRC##*/}" in
      recovery_a.img) [ "$S" = a ] || payload_fail "RECOVERY_WRONG_SLOT" ;;
      recovery_b.img) [ "$S" = b ] || payload_fail "RECOVERY_WRONG_SLOT" ;;
    esac
    magic_ok "$SRC" || payload_fail "RECOVERY_INVALID"
    # Preserve an existing first-copy backup before replacing the active recovery slot.
    backup_recoveries
    if blk_setrw "$B"; then
      sysupd_log "recovery-reflash setrw ok dev=$B"
    else
      sysupd_log "recovery-reflash setrw fail dev=$B"
    fi
    # The standalone section may run before any OTA worker, so the work folder
    # is not guaranteed to exist yet; the dd error file needs it.
    mkdir -p "$SU_WORK" 2>/dev/null || :
    _DDERR=$SU_WORK/dd-err.$$
    sysdiff_capture >/dev/null 2>&1 || :
    if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
      sleep 2
      if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
        sysupd_log "recovery-reflash FAIL dd slot=$S src=$SRC dev=$B err=$(tr '\n' ' ' < "$_DDERR" 2>/dev/null | head -c 200)"
        rm -f "$_DDERR" 2>/dev/null
        payload_fail "RECOVERY_DD_FAILED"
      fi
    fi
    rm -f "$_DDERR" 2>/dev/null
    sync
    if ! _VR=$(verify_write "$SRC" "$B"); then
      sysupd_log "recovery-reflash FAIL verify slot=$S src=$SRC dev=$B"
      payload_fail "RECOVERY_VERIFY"
    fi
    sysupd_log "recovery-reflash OK slot=$S src=$SRC dev=$B sha=$_VR"
    timeline_log recovery reflash ok slot=$S src=$SRC
    say "OK_RECOVERY:$S:$SRC"
}

action_recovery_flash_both() {
    lock_acquire recovery_flash || payload_fail "BUSY"
    trap 'lock_release recovery_flash' EXIT
    SRC=${2:-}
    [ -n "$SRC" ] || payload_fail "RECOVERY_SOURCE_MISSING"
    recovery_src_ok "$SRC" || payload_fail "RECOVERY_BAD_TARGET"
    magic_ok "$SRC" || payload_fail "RECOVERY_INVALID"
    BA=/dev/block/by-name/recovery_a
    BB=/dev/block/by-name/recovery_b
    [ -e "$BA" ] || payload_fail "RECOVERY_DEVICE_MISSING"
    [ -e "$BB" ] || payload_fail "RECOVERY_DEVICE_MISSING"
    backup_recoveries
    mkdir -p "$SU_WORK" 2>/dev/null || :
    _DDERR=$SU_WORK/dd-err.$$
    sysdiff_capture >/dev/null 2>&1 || :
    _OKB=0
    for B in "$BA" "$BB"; do
      if blk_setrw "$B"; then
        sysupd_log "recovery-flash-both setrw ok dev=$B"
      else
        sysupd_log "recovery-flash-both setrw fail dev=$B"
      fi
      if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
        sleep 2
        if ! dd if="$SRC" of="$B" bs=4M 2>"$_DDERR"; then
          sysupd_log "recovery-flash-both FAIL dd dev=$B err=$(tr '\n' ' ' < "$_DDERR" 2>/dev/null | head -c 200)"
          rm -f "$_DDERR" 2>/dev/null
          payload_fail "RECOVERY_DD_FAILED"
        fi
      fi
      sync
      if ! _VR=$(verify_write "$SRC" "$B"); then
        sysupd_log "recovery-flash-both FAIL verify dev=$B"
        payload_fail "RECOVERY_VERIFY"
      fi
      sysupd_log "recovery-flash-both OK dev=$B sha=$_VR"
      _OKB=$((_OKB+1))
    done
    rm -f "$_DDERR" 2>/dev/null
    timeline_log recovery reflash-both ok src=$SRC
    say "OK_RECOVERY_BOTH:$_OKB:$SRC"
}

action_sysupd_src() {
    if _V=$(cache_get src.sysupd 2); then say "$_V"; return; fi
    SU_SRC=$(sysupd_sources)
    SU_ACTIVE=$(slot)
    SU_ACTIVE=${SU_ACTIVE#_}
    [ -n "$SU_ACTIVE" ] || SU_ACTIVE=none
    SU_DONE_SLOT=$(sysupd_done_slot) || SU_DONE_SLOT=none
    if apatch_detected; then SU_APATCH=yes; else SU_APATCH=no; fi
    SU_ROOT=$(root_kind) || SU_ROOT=none
    SU_INACTIVE=$(inactive_slot) || SU_INACTIVE=none
    SU_REC=$(sysupd_recovery_list "$SU_DONE_SLOT")
    SU_REC_T=$(printf '%s' "$SU_REC" | tr '|' '\n' | while IFS= read -r _R; do
      [ -n "$_R" ] || continue
      _ET=$(recovery_identify "$_R" 2>/dev/null) || _ET=Unknown
      [ -n "$_ET" ] || _ET=Unknown
      printf '%s|' "$_ET"
    done)
    SU_BOOT=$(sysupd_boot_list)
    _V="SOURCES=$SU_SRC ACTIVE=$SU_ACTIVE INACTIVE=$SU_INACTIVE APATCH=$SU_APATCH ROOT=$SU_ROOT DONE=$SU_DONE_SLOT RECOVERY=$SU_REC RECOVERY_TYPES=$SU_REC_T BOOTS=$SU_BOOT"
    cache_set src.sysupd "$_V" 2>/dev/null
    say "$_V"
}

action_sysupd_meta() {
    sysupd_meta_info "${2:-}"
}

action_sysupd_start() {
    lock_acquire sysupd_start || { say 'ERROR=BUSY'; exit 1; }
    trap 'lock_release sysupd_start' EXIT
    if sysupd_busy; then say 'RUNNING=1'; exit 0; fi
    # A LineageOS apply must not run concurrently on the same inactive slot.
    if [ -f "$ROOT/losupd-status" ] && grep -q '^STATE=running' "$ROOT/losupd-status" 2>/dev/null; then
      _LP=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$ROOT/losupd-status" 2>/dev/null)
      case "$_LP" in ''|*[!0-9]*) _LP=0 ;; esac
      if [ "$_LP" -gt 0 ] && kill -0 "$_LP" 2>/dev/null; then
        say 'RUNNING=1'; exit 0
      fi
    fi
    sysupd_start "${2:-}"
}

action_sysupd_worker() {
    sysupd_worker "${2:-}"
}

action_sysupd_status() {
    say "$(sysupd_state_out)"
}

action_sysupd_cancel() {
    sysupd_cancel
}

action_sysupd_recovery() {
    sysupd_recovery_run "${2:-}"
}

action_sysupd_boot() {
    sysupd_boot_run "${2:-}"
}

action_losupd_src() {
    losupd_setvars
    if _V=$(cache_get src.losupd 2); then say "$_V"; return; fi
    SU_SRC=$(losupd_sources)
    SU_ACTIVE=$(slot)
    SU_ACTIVE=${SU_ACTIVE#_}
    [ -n "$SU_ACTIVE" ] || SU_ACTIVE=none
    SU_DONE_SLOT=$(sysupd_done_slot) || SU_DONE_SLOT=none
    if apatch_detected; then SU_APATCH=yes; else SU_APATCH=no; fi
    SU_ROOT=$(root_kind) || SU_ROOT=none
    SU_INACTIVE=$(inactive_slot) || SU_INACTIVE=none
    SU_REC=$(sysupd_recovery_list "$SU_DONE_SLOT")
    SU_REC_T=$(printf '%s' "$SU_REC" | tr '|' '\n' | while IFS= read -r _R; do
      [ -n "$_R" ] || continue
      _ET=$(recovery_identify "$_R" 2>/dev/null) || _ET=Unknown
      [ -n "$_ET" ] || _ET=Unknown
      printf '%s|' "$_ET"
    done)
    SU_BOOT=$(sysupd_boot_list)
    _V="SOURCES=$SU_SRC ACTIVE=$SU_ACTIVE INACTIVE=$SU_INACTIVE APATCH=$SU_APATCH ROOT=$SU_ROOT DONE=$SU_DONE_SLOT RECOVERY=$SU_REC RECOVERY_TYPES=$SU_REC_T BOOTS=$SU_BOOT"
    cache_set src.losupd "$_V" 2>/dev/null
    say "$_V"
}

action_losupd_meta() {
    losupd_setvars
    sysupd_meta_info "${2:-}"
}

action_losupd_start() {
    lock_acquire losupd_start || { say 'ERROR=BUSY'; exit 1; }
    trap 'lock_release losupd_start' EXIT
    losupd_setvars
    if sysupd_busy; then say 'RUNNING=1'; exit 0; fi
    # The crDroid updater must not run concurrently on the same inactive slot.
    if [ -f "$ROOT/sysupd-status" ] && grep -q '^STATE=running' "$ROOT/sysupd-status" 2>/dev/null; then
      _SP=$(sed -n 's/.*PID=\([0-9][0-9]*\).*/\1/p' "$ROOT/sysupd-status" 2>/dev/null)
      case "$_SP" in ''|*[!0-9]*) _SP=0 ;; esac
      if [ "$_SP" -gt 0 ] && kill -0 "$_SP" 2>/dev/null; then
        say 'RUNNING=1'; exit 0
      fi
    fi
    sysupd_start "${2:-}"
}

action_losupd_worker() {
    losupd_setvars
    sysupd_worker "${2:-}"
}

action_losupd_status() {
    losupd_setvars
    sysupd_state_out
}

action_losupd_cancel() {
    losupd_setvars
    sysupd_cancel
}

action_losupd_recovery() {
    losupd_setvars
    sysupd_recovery_run "${2:-}"
}

action_losupd_boot() {
    losupd_setvars
    sysupd_boot_run "${2:-}"
}

action_timeline() {
    case "${2:-}" in
      clear)
        : > "$ROOT/timeline.log" 2>/dev/null
        say "OK_CLEAR_TIMELINE"
        ;;
      *)
        _TL=""
        if [ -f "$ROOT/timeline.log" ]; then
          if [ -n "$2" ]; then
            case "$2" in *[!A-Za-z0-9._-]*) say "ERROR=BAD_FILTER" ;; *) _TL=$(grep -F "|$2|" "$ROOT/timeline.log" 2>/dev/null | tail -n 100 | base64 -w0 2>/dev/null) ;; esac
          else
            _TL=$(tail -n 50 "$ROOT/timeline.log" 2>/dev/null | base64 -w0 2>/dev/null)
          fi
        fi
        say "$_TL"
        ;;
    esac
}

# ---- self-tests -----------------------------------------------------------
# RDES_UNIT_TEST=1 exercises the cache and lock helpers in isolation and exits
# before the dispatcher, so CI can verify them without a device or root.
# Prints CACHE_LOCK_UNIT_TEST_OK on success, exits non-zero on failure.
if [ "$RDES_UNIT_TEST" = 1 ]; then
  TMPD="${TMPDIR:-/tmp}/rdes-unit-$$"
  rm -rf "$TMPD"
  mkdir -p "$TMPD" || { echo UNIT_NO_TMPDIR; exit 1; }
  ROOT=$TMPD
  # cache_set/cache_get roundtrip
  cache_set t_key hello
  cache_get t_key 60 | grep -qx hello || { echo CACHE_UNIT_TEST_FAIL; exit 1; }
  # An expired entry must miss
  printf 'x\n' > "$ROOT/.cache/t_old"
  touch -t 200001010000 "$ROOT/.cache/t_old" 2>/dev/null
  if cache_get t_old 60 >/dev/null 2>&1; then echo CACHE_UNIT_TEST_FAIL_TTL; exit 1; fi
  # Lock acquire/release, duplicate acquire, stale reclaim
  lock_acquire t_lock || { echo LOCK_UNIT_TEST_FAIL_ACQ; exit 1; }
  if lock_acquire t_lock; then echo LOCK_UNIT_TEST_FAIL_DUP; exit 1; fi
  rm -rf "$ROOT/.lock-t_stale"
  mkdir -p "$ROOT/.lock-t_stale"
  printf '999999\n' > "$ROOT/.lock-t_stale/pid"
  lock_acquire t_stale || { echo LOCK_UNIT_TEST_FAIL_STALE; exit 1; }
  lock_release t_stale
  lock_release t_lock
  [ ! -e "$ROOT/.lock-t_lock" ] || { echo LOCK_UNIT_TEST_FAIL_REL; exit 1; }
  rm -rf "$TMPD"
  echo CACHE_LOCK_UNIT_TEST_OK
  exit 0
fi

case "$ACT" in
  status)
    action_status "$@"
    ;;
  log)
    action_log "$@"
    ;;
  log-clear)
    action_log_clear "$@"
    ;;
  flash-stats)
    action_flash_stats "$@"
    ;;
  prepare)
    action_prepare "$@"
    ;;
  disable)
    action_disable "$@"
    ;;
  enable)
    action_enable "$@"
    ;;
  restore)
    action_restore "$@"
    ;;
  hook-update)
    action_hook_update "$@"
    ;;
  restore-script-update)
    action_restore_script_update "$@"
    ;;
  hook-update-worker)
    action_hook_update_worker "$@"
    ;;
  hook-update-start)
    action_hook_update_start "$@"
    ;;
  hook-update-status)
    action_hook_update_status "$@"
    ;;
  hook-update-result)
    action_hook_update_result "$@"
    ;;
  doctor)
    action_doctor "$@"
    ;;
  play-reset)
    action_play_reset "$@"
    ;;
  crdroid)
    action_crdroid "$@"
    ;;
  space)
    action_space "$@"
    ;;
  clear-staged)
    action_clear_staged "$@"
    ;;
  dump-on)
    action_dump_on "$@"
    ;;
  export)
    action_export "$@"
    ;;
  preflash)
    action_preflash "$@"
    ;;
  snap)
    action_snap "$@"
    ;;
  sysdiff)
    action_sysdiff "$@"
    ;;
  backup-inv)
    action_backup_inv "$@"
    ;;
  backup-clear)
    action_backup_clear "$@"
    ;;
  snap-clean)
    action_snap_clean "$@"
    ;;
  update-check)
    action_update_check "$@"
    ;;
  rdes-upd-list)
    action_rdes_upd_list "$@"
    ;;
  rdes-upd-download)
    action_rdes_upd_download "$@"
    ;;
  rdes-upd-worker)
    action_rdes_upd_worker "$@"
    ;;
  rdes-upd-status)
    action_rdes_upd_status "$@"
    ;;
  rdes-upd-verify)
    action_rdes_upd_verify "$@"
    ;;
  rdes-upd-cancel)
    action_rdes_upd_cancel "$@"
    ;;
  zamr-fetch)
    action_zamr_fetch "$@"
    ;;
  zamr-update)
    action_zamr_update "$@"
    ;;
  zamr-clean)
    action_zamr_clean "$@"
    ;;
  zamr-list)
    action_zamr_list "$@"
    ;;
  zamr-install)
    action_zamr_install "$@"
    ;;
  zamr-versions)
    action_zamr_versions "$@"
    ;;
  zamr-status)
    action_zamr_status "$@"
    ;;
  zamr-log)
    action_zamr_log "$@"
    ;;
  zamr-worker)
    action_zamr_worker "$@"
    ;;
  modules-list)
    action_modules_list "$@"
    ;;
  module-action)
    action_module_action "$@"
    ;;
  zamr-updates)
    action_zamr_updates "$@"
    ;;
  zamr-info)
    action_zamr_info "$@"
    ;;
  mirrors)
    action_mirrors "$@"
    ;;
  keybox-import)
    action_keybox_import "$@"
    ;;
  keybox-restore)
    action_keybox_restore "$@"
    ;;
  payload-src)
    action_payload_src "$@"
    ;;
  payload-list)
    action_payload_list "$@"
    ;;
  ota-worker)
    action_ota_worker "$@"
    ;;
  ota-fetch-worker)
    action_ota_fetch_worker "$@"
    ;;
  ota-status)
    action_ota_status "$@"
    ;;
  ota-device)
    action_ota_device "$@"
    ;;
  ota-devices)
    action_ota_devices "$@"
    ;;
  ota-branches)
    action_ota_branches "$@"
    ;;
  ota-fetch-start)
    action_ota_fetch_start "$@"
    ;;
  ota-fetch-status)
    action_ota_fetch_status "$@"
    ;;
  ota-list)
    action_ota_list "$@"
    ;;
  ota-download)
    action_ota_download "$@"
    ;;
  ota-verify)
    action_ota_verify "$@"
    ;;
  ota-cancel)
    action_ota_cancel "$@"
    ;;
  los-worker)
    action_los_worker "$@"
    ;;
  los-fetch-worker)
    action_los_fetch_worker "$@"
    ;;
  los-status)
    action_los_status "$@"
    ;;
  los-devices)
    action_los_devices "$@"
    ;;
  los-device-list)
    action_los_device_list "$@"
    ;;
  los-fetch-start)
    action_los_fetch_start "$@"
    ;;
  los-fetch-status)
    action_los_fetch_status "$@"
    ;;
  los-list)
    action_los_list "$@"
    ;;
  los-download)
    action_los_download "$@"
    ;;
  los-verify)
    action_los_verify "$@"
    ;;
  los-cancel)
    action_los_cancel "$@"
    ;;
  payload-dump)
    action_payload_dump "$@"
    ;;
  payload-dump-worker)
    action_payload_dump_worker "$@"
    ;;
  payload-dump-status)
    action_payload_dump_status "$@"
    ;;
  payload-dump-result)
    action_payload_dump_result "$@"
    ;;
  gapps-info)
    action_gapps_info "$@"
    ;;
  gapps-versions)
    action_gapps_versions "$@"
    ;;
  gapps-releases)
    action_gapps_releases "$@"
    ;;
  gapps-fetch-worker)
    action_gapps_fetch_worker "$@"
    ;;
  gapps-fetch-start)
    action_gapps_fetch_start "$@"
    ;;
  gapps-fetch-status)
    action_gapps_fetch_status "$@"
    ;;
  gapps-list)
    action_gapps_list "$@"
    ;;
  gapps-download)
    action_gapps_download "$@"
    ;;
  gapps-verify)
    action_gapps_verify "$@"
    ;;
  gapps-status)
    action_gapps_status "$@"
    ;;
  gapps-cancel)
    action_gapps_cancel "$@"
    ;;
  gapps-worker)
    action_gapps_worker "$@"
    ;;
  recovery-src)
    action_recovery_src "$@"
    ;;
  recovery-reflash)
    action_recovery_reflash "$@"
    ;;
  recovery-flash-both)
    action_recovery_flash_both "$@"
    ;;
  sysupd-src)
    action_sysupd_src "$@"
    ;;
  sysupd-meta)
    action_sysupd_meta "$@"
    ;;
  sysupd-start)
    action_sysupd_start "$@"
    ;;
  sysupd-worker)
    action_sysupd_worker "$@"
    ;;
  sysupd-status)
    action_sysupd_status "$@"
    ;;
  sysupd-cancel)
    action_sysupd_cancel "$@"
    ;;
  sysupd-recovery)
    action_sysupd_recovery "$@"
    ;;
  sysupd-boot)
    action_sysupd_boot "$@"
    ;;
  losupd-src)
    action_losupd_src "$@"
    ;;
  losupd-meta)
    action_losupd_meta "$@"
    ;;
  losupd-start)
    action_losupd_start "$@"
    ;;
  losupd-worker)
    action_losupd_worker "$@"
    ;;
  losupd-status)
    action_losupd_status "$@"
    ;;
  losupd-cancel)
    action_losupd_cancel "$@"
    ;;
  losupd-recovery)
    action_losupd_recovery "$@"
    ;;
  losupd-boot)
    action_losupd_boot "$@"
    ;;
  timeline)
    action_timeline "$@"
    ;;
  *)
    say "usage: webui.sh status|space|log|log-clear|prepare|disable|enable|restore|hook-update|restore-script-update|hook-update-worker|hook-update-start|hook-update-status|hook-update-result|doctor|play-reset|crdroid|clear-staged|dump-on|export|timeline|preflash|snap|sysdiff|backup-inv|backup-clear|mirrors|keybox-import|keybox-restore|payload-src|payload-list|payload-dump|rdes-upd-list|rdes-upd-download|rdes-upd-worker|rdes-upd-status|rdes-upd-verify|rdes-upd-cancel|zamr-fetch|zamr-update|zamr-clean|zamr-list|zamr-install|zamr-status|zamr-log|modules-list|zamr-updates|ota-worker|ota-fetch-worker|ota-status|ota-device|ota-devices|ota-branches|ota-fetch-start|ota-fetch-status|ota-list|ota-download|ota-verify|ota-cancel|los-worker|los-fetch-worker|los-status|los-devices|los-device-list|los-fetch-start|los-fetch-status|los-list|los-download|los-verify|los-cancel|gapps-info|gapps-versions|gapps-releases|gapps-fetch-worker|gapps-fetch-start|gapps-fetch-status|gapps-list|gapps-download|gapps-verify|gapps-status|gapps-cancel|gapps-worker|recovery-src|recovery-reflash|recovery-flash-both|sysupd-src|sysupd-meta|sysupd-start|sysupd-worker|sysupd-status|sysupd-cancel|sysupd-recovery|sysupd-boot|flash-stats|losupd-src|losupd-meta|losupd-start|losupd-worker|losupd-status|losupd-cancel|losupd-recovery|losupd-boot|module-action|payload-dump-result|payload-dump-status|payload-dump-worker|snap-clean|update-check|zamr-info|zamr-versions|zamr-worker"
    exit 1
    ;;
esac
