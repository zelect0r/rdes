#!/system/bin/sh
#
# Root Disable Enable Switch — Root deaktivieren
#
# Erster Aufruf: bestätigt nur (Marker wird angelegt).
# Zweiter Aufruf: flasht /sdcard/Download/rdes/boot.img auf den
# aktiven Boot-Slot und schreibt die OrangeFox-ORS für die Rückkehr.
#
# Danach: OrangeFox booten -> root-on.zip wird automatisch installiert und
# flasht apatch*.img aus demselben Ordner zurück.

DIR=/sdcard/Download/rdes
STORE=/data/adb/rdes
MARK=$STORE/disable-root
IMG=$DIR/boot.img

say() { printf '%s\n' "$*"; }

if [ ! -f "$MARK" ]; then
  : > "$MARK" 2>/dev/null
  say "Root Disable Enable Switch: action.sh erneut ausfuehren, um Root zu deaktivieren."
  exit 0
fi

# Off-Image: User-Datei hat Vorrang, sonst gesichertes Default
[ -f "$IMG" ] || IMG=$STORE/images/boot-off.img
if [ ! -f "$IMG" ]; then
  say "Root Disable Enable Switch: kein boot.img gefunden."
  exit 1
fi

if ! dd if="$IMG" bs=8 count=1 2>/dev/null | grep -q 'ANDROID!'; then
  say "Root Disable Enable Switch: keine ANDROID!-Magic in $IMG"
  exit 1
fi

# Aktiven Slot bestimmen
SLOT=$(getprop ro.boot.slot_suffix 2>/dev/null)
if [ -z "$SLOT" ]; then
  SLOT=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null \
    | grep '^androidboot.slot_suffix=' | head -1 | cut -d= -f2)
fi
if [ -z "$SLOT" ]; then
  say "Root Disable Enable Switch: Boot-Slot unbekannt."
  exit 1
fi
BOOT=/dev/block/by-name/boot$SLOT
if [ ! -e "$BOOT" ]; then
  say "Root Disable Enable Switch: $BOOT fehlt."
  exit 1
fi

# On-Image fuer OrangeFox bereitstellen, falls der User keins ablegt
FOUND=0
for f in "$DIR"/apatch*.img; do
  [ -f "$f" ] && FOUND=1 && break
done
if [ "$FOUND" = "0" ] && [ -f "$STORE/images/boot-on.img" ]; then
  cp "$STORE/images/boot-on.img" "$DIR/apatch.img" 2>/dev/null
fi

# OrangeFox Auto-Restore vorbereiten (ORS wird beim Recovery-Start verbraucht).
# OrangeFox unterstützt in der ORS den Befehl "cmd", der direkt eine Shell-Zeile
# ausführt. Das ist zuverlässiger als "install root-on.zip" (kein Zip-Installer,
# keine Signaturprüfung). USER-Images haben weiterhin Vorrang.
ORS=/cache/recovery/openrecoveryscript
ORS_CMD='cmd F=$(ls /sdcard/Download/rdes/apatch*.img /data/media/0/Download/rdes/apatch*.img 2>/dev/null | head -1); [ -n "$F" ] || F=/data/adb/rdes/images/boot-on.img; S=$(getprop ro.boot.slot_suffix 2>/dev/null); [ -n "$S" ] || S=$(grep -o "androidboot.slot_suffix=[^ ]*" /proc/cmdline | head -1 | cut -d= -f2); B=/dev/block/by-name/boot$S; [ -e "$B" ] || B=/dev/block/by-name/boot; dd if="$F" of="$B" bs=4M 2>/dev/null && sync'
if ! printf '%s\nreboot\n' "$ORS_CMD" > "$ORS" 2>/dev/null; then
  say "Root Disable Enable Switch: ORS nicht schreibbar."
  exit 1
fi
chmod 0644 "$ORS" 2>/dev/null

# Stock-Image flashen
if ! dd if="$IMG" of="$BOOT" bs=4M 2>/dev/null; then
  say "Root Disable Enable Switch: dd fehlgeschlagen."
  exit 1
fi
sync
rm -f "$MARK"

say "Root Disable Enable Switch: Stock-Image geflasht. Nach Reboot ist Root aus."
say "Root Disable Enable Switch: OrangeFox booten -> apatch*.img wird automatisch zurueckgeflasht."
