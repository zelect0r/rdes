#!/system/bin/sh
# Dritte Stufe: Herkunft der su-Regel in den ROM-CIL-Quellen + apd sepolicy.

CIL=/system/etc/selinux/plat_sepolicy.cil

echo "===== alle su-Zeilen in plat_sepolicy.cil ====="
grep -n -E '(^|[[:space:]]|\()su([[:space:])\]]|$)' "$CIL" 2>/dev/null | head -100

echo ""
echo "===== shell -> su Regeln ====="
grep -n -E 'shell su|su_exec|typetransition|typeTransition' "$CIL" 2>/dev/null \
  | grep -E 'su|shell' | head -100

echo ""
echo "===== Kontext um (type su) ====="
n=$(grep -n '^(type su)$' "$CIL" 2>/dev/null | head -1 | cut -d: -f1)
if [ -n "$n" ]; then
  s=$((n - 5)); e=$((n + 25))
  sed -n "${s},${e}p" "$CIL" 2>/dev/null
else
  echo "(type su) nicht gefunden"
fi

echo ""
echo "===== apd sepolicy help ====="
/data/adb/ap/bin/apd sepolicy --help 2>&1 | head -100

echo ""
echo "===== geladene Policy: su-Kontext-Sid mun? ====="
cat /sys/fs/selinux/policy 2>/dev/null | strings -n 2 2>/dev/null \
  | grep -E '^su(_exec|_key)?$|^magisk(_file)?$' | sort -u
