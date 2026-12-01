#!/system/bin/sh
# Wird vom APatch-Installer gesourct. Keine `exit`-Anweisung verwenden.

for script in "$MODPATH/action.sh" "$MODPATH/tools/webui.sh" "$MODPATH/tools/payload_dump" "$MODPATH/tools/patch-orangefox.sh"; do
    [ -f "$script" ] && chmod 0755 "$script"
done

if command -v ui_print >/dev/null 2>&1; then
    ui_print "- Root Disable Enable Switch installed"
    ui_print "- WebUI helper: $MODPATH/tools/webui.sh"
fi
