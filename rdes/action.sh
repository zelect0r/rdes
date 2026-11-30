#!/system/bin/sh
#
# Root Disable Enable Switch - Modul-Action.
# Erster Aufruf: bestätigen (Marker wird angelegt).
# Zweiter Aufruf: Stock-Image flashen + OrangeFox-ORS schreiben.
#
# Die gesamte Logik liegt in tools/webui.sh, damit Action und WebUI nicht
# auseinanderlaufen koennen (Bilder, Slot, ORS, Aufraeumen).

HELPER=/data/adb/modules/rdes/tools/webui.sh

if [ ! -f "$HELPER" ]; then
  printf '%s\n' "Root Disable Enable Switch: Helper fehlt: $HELPER"
  exit 1
fi

exec /system/bin/sh "$HELPER" disable
