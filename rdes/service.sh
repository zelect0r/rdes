#!/system/bin/sh
#
# Root Disable Enable Switch — boot service.
# When root comes back (also via the OrangeFox auto-restore), put the saved
# crDroid keybox back into Settings.Secure and into /data/adb/tricky_store/.
# The helper is a no-op unless rdes actually imported a keybox earlier.

HELPER=/data/adb/modules/rdes/tools/webui.sh

[ -f "$HELPER" ] || exit 0

# Settings.Secure is not usable until system_server has finished booting.
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] && break
  sleep 5
done

[ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || exit 0

exec /system/bin/sh "$HELPER" keybox-restore
