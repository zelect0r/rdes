#!/bin/sh
# Local smoke test for the crDroid System Updater build policy.
# No device and no network needed.
set -eu

cd "$(dirname "$0")/../.."
HELPER=rdes/tools/webui.sh
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM

# The policy function is the single source of truth. Extract it so the test
# always runs the shipped code and not a copy of it.
awk '/^sysupd_eval_build\(\) \{/,/^\}/' "$HELPER" > "$TMP/eval.sh"
if [ ! -s "$TMP/eval.sh" ]; then
  echo 'smoke_spl failed: could not extract sysupd_eval_build from '"$HELPER"
  exit 1
fi
. "$TMP/eval.sh"

# Stubs for the device calls. The ROM values are what the policy compares
# against, so they are fixed here.
getprop() { case "$1" in ro.build.date.utc) printf '%s' "$FAKE_NOW" ;; esac; }
installed_spl() { printf '%s' "$FAKE_INST_SPL"; }

FAKE_NOW=1700000000
FAKE_INST_SPL=2026-11-01
fails=0

check() {
  label=$1
  pts=$2
  spl=$3
  want=$4
  _INST_SPL=$FAKE_INST_SPL
  meta="PAYLOAD_OFF=1 PAYLOAD_SIZE=2 PROPS_OFF=3 PROPS_SIZE=4 POST_TS=$pts POST_SPL=$spl"
  sysupd_eval_build "$meta"
  if [ "$_DG" != "$want" ]; then
    printf 'smoke_spl failed: %s -> DG=%s, expected %s\n' "$label" "$_DG" "$want"
    fails=$((fails+1))
  fi
}

# A newer build may carry the installed SPL or a newer one.
check 'newer build, same SPL' 1700000001 2026-11-01 0
check 'newer build, newer SPL' 1700000001 2026-12-01 0
# A newer build with a lower SPL is an anti-rollback attempt.
check 'newer build, lower SPL' 1700000001 2026-10-01 2
# An older build with the same or a newer SPL is a legal downgrade.
check 'older build, same SPL' 1600000000 2026-11-01 1
check 'older build, newer SPL' 1600000000 2026-12-01 1
# An older build with a lower SPL stays rejected.
check 'older build, lower SPL' 1600000000 2026-10-01 2
# A downgrade that cannot be compared stays rejected.
check 'older build, no SPL' 1600000000 '' 2
check 'newer build, no SPL' 1700000001 '' 0
check 'same build, same SPL' 1700000000 2026-11-01 0

if [ "$fails" -ne 0 ]; then
  exit 1
fi
echo 'smoke_spl OK: same SPL and newer accepted, lower SPL rejected, downgrade detected'