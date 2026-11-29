#!/system/bin/sh
# Zweite Stufe: Selinuxfs-Semantik und Typen in der geladenen Policy.
# Read-only, ausführen als root.

echo "===== errno / access oracle ====="
for q in \
  'u:r:shell:s0 u:r:init:s0 process transition' \
  'u:r:shell:s0 u:r:su:s0 process transition' \
  'u:r:shell:s0 u:r:magisk:s0 process transition' \
  'u:r:app_zygote:s0 u:r:app_zygote:s0 process setcurrent'; do
  : > /data/local/tmp/.seerr
  printf '%s\n' "$q" > /sys/fs/selinux/access 2>/data/local/tmp/.seerr
  rc=$?
  echo "q=[$q]"
  echo "  rc=$rc err=[$(cat /data/local/tmp/.seerr)] result=[$(cat /sys/fs/selinux/access 2>/dev/null)]"
done
rm -f /data/local/tmp/.seerr

echo ""
echo "===== context validity oracle ====="
for c in u:r:su:s0 u:r:magisk:s0 u:r:ksu:s0 u:r:app_zygote:s0 \
         u:r:shell:s0 u:r:duck_sentinel:s0; do
  : > /data/local/tmp/.seerr
  printf '%s\n' "$c" > /sys/fs/selinux/context 2>/data/local/tmp/.seerr
  rc=$?
  echo "ctx=[$c] rc=$rc err=[$(cat /data/local/tmp/.seerr)] result=[$(cat /sys/fs/selinux/context 2>/dev/null)]"
done
rm -f /data/local/tmp/.seerr

echo ""
echo "===== types in live policy (strings -n 2) ====="
cat /sys/fs/selinux/policy 2>/dev/null | strings -n 2 2>/dev/null \
  | grep -E '^(su|su_exec|su_key|magisk|magisk_file|ksu|ksu_file|app_zygote|shell|init|untrusted_app)$' \
  | sort -u

echo ""
echo "===== su-ish strings in live policy ====="
cat /sys/fs/selinux/policy 2>/dev/null | strings -n 2 2>/dev/null \
  | grep -E 'su|magisk|ksu' | sort -u | head -40

echo ""
echo "===== policy-Dateien auf dem Gerät ====="
find /dev /data/adb /system/etc/selinux -maxdepth 4 -type f \
  \( -name '*sepolicy*' -o -name '*policy*.cil' \) 2>/dev/null | head -50

echo ""
echo "===== apd help ====="
/data/adb/ap/bin/apd --help 2>&1 | head -60

echo ""
echo "===== Kernel-Marker ====="
cat /proc/version 2>/dev/null
