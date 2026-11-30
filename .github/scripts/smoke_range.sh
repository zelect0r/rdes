#!/bin/sh
# Local smoke test for the OTA range engine. No device and no network needed.
set -eu

cd "$(dirname "$0")/../.."
HELPER=rdes/tools/webui.sh
SERVER=.github/scripts/range_server.py
TMP=$(mktemp -d)
SRV_PID=
cleanup() {
  [ -z "$SRV_PID" ] || { kill "$SRV_PID" 2>/dev/null || true; wait "$SRV_PID" 2>/dev/null || true; }
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

python3 - "$TMP/payload.bin" <<'PY'
import sys
with open(sys.argv[1], 'wb') as f:
    for i in range(4096):
        f.write(b'rdes-range-%06d-' % i * 16)
PY
HASH=$(sha256sum "$TMP/payload.bin" | cut -d' ' -f1)
SIZE=$(stat -c %s "$TMP/payload.bin")

start_server() {
  MODE=$1
  rm -f "$TMP/port"
  RANGE_MODE=$MODE SERVE_FILE="$TMP/payload.bin" PORT_FILE="$TMP/port" \
    python3 "$SERVER" > "$TMP/server.log" 2>&1 &
  SRV_PID=$!
  N=0
  while [ ! -s "$TMP/port" ]; do
    N=$((N + 1))
    [ "$N" -lt 100 ] || { echo "server did not start" >&2; cat "$TMP/server.log" >&2; exit 1; }
    sleep 0.05
  done
  PORT=$(cat "$TMP/port")
}

stop_server() {
  kill "$SRV_PID" 2>/dev/null || true
  wait "$SRV_PID" 2>/dev/null || true
  SRV_PID=
}

run_worker() {
  # Run in a separate shell: ota_worker uses wait with no arguments, which
  # would otherwise also wait for the HTTP server started by this script.
  WORKER_HELPER=$HELPER \
  WORKER_DIR="$TMP/out" \
  WORKER_STATE="$TMP/status" \
  WORKER_PARTS="$TMP/parts" \
  WORKER_URL="http://127.0.0.1:$PORT/payload" \
  WORKER_FILE="$TMP/out/payload.bin" \
  WORKER_HASH=$HASH \
  WORKER_SIZE=$SIZE \
  WORKER_THREADS=$1 \
  WORKER_RETRY=${2:-0} \
  sh -c '
    . "$WORKER_HELPER" >/dev/null 2>&1 || true
    DIR=$WORKER_DIR
    OTA_STATE=$WORKER_STATE
    OTA_PARTS=$WORKER_PARTS
    ota_worker "$WORKER_URL" "$WORKER_FILE" "$WORKER_HASH" \
      "$WORKER_SIZE" "$WORKER_THREADS" smoke "$WORKER_RETRY"
  ' sh status
}

check_done() {
  grep -q '^STATE=done' "$TMP/status" || { echo "expected done state" >&2; exit 1; }
  grep -q 'DETAIL=sha256_ok' "$TMP/status" || { echo "expected sha256_ok" >&2; exit 1; }
  [ "$(sha256sum "$TMP/out/payload.bin" | cut -d' ' -f1)" = "$HASH" ] || {
    echo "payload hash mismatch" >&2; exit 1;
  }
}

mkdir -p "$TMP/out"

start_server range
run_worker 4 0
check_done
rm -f "$TMP/out/payload.bin"
stop_server

start_server none
run_worker 8 0
check_done
rm -f "$TMP/out/payload.bin"
run_worker 8 1 || true
grep -q '^STATE=failed' "$TMP/status" || { echo "expected failed state" >&2; exit 1; }
grep -q 'DETAIL=BAD_RANGE' "$TMP/status" || { echo "expected BAD_RANGE" >&2; exit 1; }
stop_server

echo "range smoke OK: ranges, 200-fallback, BAD_RANGE guard"
