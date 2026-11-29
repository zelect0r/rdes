#!/system/bin/sh
# Offline-Test: kann magiskpolicy/apd die Regel shell->su entfernen?
# Es wird NICHT live geladen, nur in Dateien geschrieben.

APD=/data/adb/ap/bin/apd
L=/data/local/tmp/live_policy
P=/data/local/tmp/patched_policy

echo "===== live policy dumpen ====="
cat /sys/fs/selinux/policy > "$L" 2>/dev/null
echo "size=$(wc -c < "$L" 2>/dev/null)"

echo ""
echo "===== Original: Regeln mit su ====="
$APD sepolicy --load "$L" --print-rules 2>/dev/null \
  | grep -E 'shell.*su|su.*shell|^allow su|su_exec' | head -40

echo ""
echo "===== deny anwenden (offline) ====="
$APD sepolicy --load "$L" 'deny shell su process transition' --save "$P" 2>&1
echo "rc=$? size_patched=$(wc -c < "$P" 2>/dev/null)"

echo ""
echo "===== Patch-Version: Regeln mit su ====="
if [ -s "$P" ]; then
  $APD sepolicy --load "$P" --print-rules 2>/dev/null \
    | grep -E 'shell.*su|su.*shell|^allow su|su_exec' | head -40
else
  echo "keine gepatchte Policy erzeugt"
fi

echo ""
echo "===== Vergleich ====="
if [ -s "$P" ]; then
  if cmp -s "$L" "$P"; then
    echo "IDENTISCH -> deny hat nichts geaendert"
  else
    echo "UNTERSCHIEDLICH -> deny hat die Policy veraendert"
  fi
fi

echo ""
echo "===== alternatives Statement: deny mit neverallow? ====="
$APD sepolicy --load "$L" 'deny shell su process transition' --print-rules 2>&1 \
  | grep -E 'shell.*su|su.*shell' | head -20
