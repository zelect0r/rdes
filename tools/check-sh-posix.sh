#!/bin/sh
# Check every shell script in the repository for common bashisms that sh -n
# does not catch: [[, local, select, ${var//}, ${!var}, &>, word+= and
# process substitution. Full-line comments are ignored. The checker's own
# file is skipped because it deliberately uses awk program syntax.
#
# Usage: sh tools/check-sh-posix.sh
# Exit 0 when clean, 1 with a report when findings exist.

set -u

TMP="${TMPDIR:-/tmp}/rdes-check-posix-$$"
: > "$TMP"
trap 'rm -f "$TMP"' EXIT HUP INT TERM

find . -path ./.git -prune -o -name '*.sh' -type f -print \
  | while IFS= read -r F; do
      case "$F" in
        */check-sh-posix.sh) continue ;;
      esac
      awk -v FILE="$F" '
        function warn(n, line) { printf "%s:%d: %s\n", FILE, n, line }
        {
          if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/) next
          s = $0
          n = NR
          if (s ~ /\[\[([^:]|$)/) warn(n, s)
          if (s ~ /(^|[[:space:];&|({])local([[:space:]]|$)/) warn(n, s)
          if (s ~ /(^|[[:space:];&|({])select([[:space:]]|$)/) warn(n, s)
          if (s ~ /&\>/) warn(n, s)
          if (s ~ /[A-Za-z_][A-Za-z0-9_]*[+]=/) warn(n, s)
          if (s ~ /[<>][(]/) warn(n, s)
          if (index(s, "${") && index(s, "//") > index(s, "${") && index(s, "}") > index(s, "//")) warn(n, s)
          if (index(s, "${!") > 0) warn(n, s)
        }' "$F" >> "$TMP"
    done

if [ -s "$TMP" ]; then
  cat "$TMP"
  echo 'POSIX check FAILED'
  exit 1
fi
echo 'POSIX check OK'
exit 0
