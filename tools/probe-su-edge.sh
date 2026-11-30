#!/system/bin/sh
#
# probe-su-edge.sh - read-only origin check for "shell -> su:process transition"
#
# Ziel: Feststellen, ob der Typ `su` bzw. die Regel shell -> su aus der
# ROM-Policy stammt oder erst nach dem Policy-Load durch den Root-Patch
# (APatch/KernelPatch, KernelSU SEPolicy-Hide, magiskpolicy --live) in die
# laufende Policy injiziert wurde.
#
# Nutzung:
#   adb push tools/probe-su-edge.sh /data/local/tmp/
#   adb shell 'su -c "sh /data/local/tmp/probe-su-edge.sh"'
#   adb pull /data/local/tmp/su-edge-origin.txt .
#
# Das Skript veraendert nichts am System. Schreibzugriffe sind nur der
# Access-Oracle (/sys/fs/selinux/access) und die Ausgabedatei.

OUT=/data/local/tmp/su-edge-origin.txt
TMP=/data/local/tmp/.su-edge.$$
LIVE=$TMP.live

: > "$OUT" 2>/dev/null || OUT=/dev/null

say() {
  printf '%s\n' "$*"
  printf '%s\n' "$*" >> "$OUT"
}

cleanup() { rm -f "$TMP" "$LIVE" 2>/dev/null; }
trap cleanup EXIT HUP INT TERM

say "===== su-edge origin probe ====="
say "time       : $(date 2>/dev/null)"
say "kernel     : $(uname -r 2>/dev/null)"
say "android    : $(getprop ro.build.version.release 2>/dev/null) / API $(getprop ro.build.version.sdk 2>/dev/null)"
say "build type : $(getprop ro.build.type 2>/dev/null)"
say "fingerprint: $(getprop ro.system.build.fingerprint 2>/dev/null || getprop ro.build.fingerprint 2>/dev/null)"
say "uid/context: $(id -u 2>/dev/null) / $(cat /proc/self/attr/current 2>/dev/null)"

if [ "$(id -u 2>/dev/null)" != "0" ]; then
  say "FEHLER: bitte als root starten (su -c 'sh ...')."
  exit 1
fi

say ""
say "--- 1) Selinuxfs surface ---"
for f in /sys/fs/selinux/enforce /sys/fs/selinux/policy /sys/fs/selinux/access \
         /sys/fs/selinux/status /dev/sepolicy; do
  if [ -e "$f" ]; then
    say "$f : $(ls -l "$f" 2>/dev/null)"
  else
    say "$f : FEHLT"
  fi
done
say "enforce = $(cat /sys/fs/selinux/enforce 2>/dev/null)"

SESEARCH=""
for p in /system/bin/sesearch /system/xbin/sesearch /data/adb/sesearch \
         /data/adb/modules/*/tools/sesearch /data/local/tmp/sesearch; do
  if [ -x "$p" ]; then SESEARCH=$p; break; fi
done
if [ -n "$SESEARCH" ]; then
  say "sesearch  : $SESEARCH"
else
  say "sesearch  : nicht gefunden (Fallback: strings + cmp)"
fi

if command -v strings >/dev/null 2>&1; then HAVE_STRINGS=1; else HAVE_STRINGS=0; fi

say ""
say "--- 2) Policy-Dateien vergleichen ---"
cat /sys/fs/selinux/policy > "$LIVE" 2>/dev/null
if [ -s "$LIVE" ]; then
  S1="?"; S2="?"
  [ -r /dev/sepolicy ] && S1=$(wc -c < /dev/sepolicy 2>/dev/null)
  S2=$(wc -c < "$LIVE" 2>/dev/null)
  say "groesse   : /dev/sepolicy=$S1  live=$S2"
  if [ -r /dev/sepolicy ] && cmp -s /dev/sepolicy "$LIVE"; then
    say "cmp       : IDENTISCH -> kein reines In-Kernel-Delta sichtbar"
  else
    say "cmp       : UNTERSCHIEDLICH -> Datei und geladene Policy weichen ab"
  fi
else
  say "live policy nicht lesbar -> Access-Oracle und CIL-Quellen nutzen"
fi

SU_STOCK="?"; SU_LIVE="?"
if [ "$HAVE_STRINGS" = "1" ]; then
  [ -r /dev/sepolicy ] && SU_STOCK=$(strings /dev/sepolicy 2>/dev/null | grep -c '^su$')
  SU_LIVE=$(strings "$LIVE" 2>/dev/null | grep -c '^su$')
  say "typ 'su'  : /dev/sepolicy=$SU_STOCK  live=$SU_LIVE"
fi

if [ -n "$SESEARCH" ]; then
  for f in /dev/sepolicy "$LIVE"; do
    [ -r "$f" ] || continue
    out=$("$SESEARCH" -A -s shell -t su -c process -p transition "$f" 2>&1 | head -10)
    say "sesearch $f:"
    say "  ${out:-<keine Regel>}"
  done
fi

say ""
say "--- 3) ROM-CIL/TE-Quellen ---"
CIL=0
for d in /system/etc/selinux /system_ext/etc/selinux /product/etc/selinux \
         /vendor/etc/selinux /odm/etc/selinux; do
  [ -d "$d" ] || continue
  hits=$(grep -R -n -E '^[[:space:]]*\(type su|^type su|^\(allow shell su|\(typetransition shell su|allow shell su ' "$d" 2>/dev/null | head -12)
  if [ -n "$hits" ]; then
    CIL=$((CIL + 1))
    say "[$d]"
    printf '%s\n' "$hits" | while IFS= read -r line; do say "  $line"; done
  fi
done
[ "$CIL" = "0" ] && say "keine su-Definition/Regel in den CIL/TE-Quellen gefunden"

say ""
say "--- 4) Live Access-Oracle (/sys/fs/selinux/access) ---"
probe() {
  q_s=$1; q_t=$2; q_c=$3; q_p=$4
  if ! printf '%s %s %s %s\n' "$q_s" "$q_t" "$q_c" "$q_p" > /sys/fs/selinux/access 2>/dev/null; then
    say "  $q_s -> $q_t ($q_c:$q_p): WRITE FEHLGESCHLAGEN (EINVAL/EACCES?)"
    return
  fi
  r=$(cat /sys/fs/selinux/access 2>/dev/null)
  a=${r%% *}
  case "$a" in
    1) v=ALLOWED ;;
    0) v=DENIED ;;
    *) v=UNKNOWN ;;
  esac
  say "  $q_s -> $q_t ($q_c:$q_p): $v  raw=[$r]"
}
probe 'u:r:shell:s0' 'u:r:su:s0' 'process' 'transition'
probe 'u:r:shell:s0' 'u:r:selinux_veil_sentinel:s0' 'process' 'transition'
probe 'u:r:shell:s0' 'u:r:init:s0' 'process' 'transition'

say ""
say "--- 5) Root-Manager / Kernel-Marker ---"
for f in /data/adb/ap/version /data/adb/ap/ap_version /data/adb/ksu/.version \
         /data/adb/magisk/.version; do
  [ -r "$f" ] && say "$f = $(cat "$f" 2>/dev/null)"
done
for b in /data/adb/ap/bin/apd /data/adb/apd /data/adb/magisk/magiskpolicy \
         /data/adb/ksu/bin/ksud; do
  [ -x "$b" ] && say "binary: $b"
done

say ""
say "===== VERDIKT ====="
if [ "$SU_STOCK" = "0" ] && [ "$SU_LIVE" != "0" ] && [ "$SU_LIVE" != "?" ]; then
  say "su-Typ nur in der geladenen Policy -> nach dem Laden injiziert."
  say "Quelle sehr wahrscheinlich Kernel-Patch (APatch/KernelPatch oder KSU SEPolicy-Hide)."
elif [ "$SU_STOCK" != "0" ] && [ "$SU_STOCK" != "?" ]; then
  if [ "$CIL" != "0" ]; then
    say "su-Typ steht in /dev/sepolicy UND in den ROM-CIL-Quellen -> aus dem ROM/Build."
  else
    say "su-Typ steht in /dev/sepolicy, aber nicht in den CIL-Quellen -> vor dem Laden gepatcht (Boot-Image/early patch)."
  fi
else
  say "strings nicht verfuegbar oder kein su-Typ gefunden -> cmp und Access-Oracle oben interpretieren."
fi
say ""
say "Report: $OUT"
