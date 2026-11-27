#!/bin/sh
# integration-test.sh: End-to-end NickelMenu qualification suite for Kobo OS 6.0
# using wolffshots/kfw.
#
# Verifies:
#   1. Static package & symbol checks (kfw test -fw 6.0.279225, kfw check -qt 6)
#   2. Clean 6.0 boot (FAT=1): Kobo.tgz install, failsafe disarm, runtime
#      res/doc provisioning, config fixture parsing, reboot persistence,
#      in-place Kobo.tgz update, screenshot capture, and clean uninstall via
#      /mnt/onboard/.adds/nm/uninstall
#
# Usage:
#   KFW=/path/to/kfw/kfw FAT=1 sh test/kfw/integration-test.sh
#
# Optional environment variables:
#   PKG        Path to Kobo.tgz (default: <repo>/Kobo.tgz)
#   FW         Target 6.0 firmware version (default: 6.0.279225)
#   ID         VM container name (default: nm-qt6)
#   FAT        Set to 1 to use a FAT32 user partition (default: 0)
set -u
export MSYS_NO_PATHCONV=1

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
FIXTURE_CFG="$SCRIPT_DIR/fixtures/config"
RES_DOC="$REPO_ROOT/res/doc"

KFW=${KFW:-kfw}
if [ -x "$KFW" ]; then
    KFW_DIR=$(CDPATH= cd -- "$(dirname -- "$KFW")" && pwd)
    KFW_BIN="$KFW_DIR/$(basename -- "$KFW")"
else
    KFW_BIN=$(command -v "$KFW" 2>/dev/null || true)
    if [ -z "$KFW_BIN" ]; then
        echo "ERROR: kfw binary not found (set KFW=/path/to/kfw/kfw)" >&2
        exit 1
    fi
    KFW_DIR=$(CDPATH= cd -- "$(dirname -- "$KFW_BIN")" && pwd)
fi

abs_path() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *)  printf '%s/%s\n' "$(pwd)" "$1" ;;
    esac
}

PKG=$(abs_path "${PKG:-$REPO_ROOT/Kobo.tgz}")
FW=${FW:-6.0.279225}
ID=${ID:-nm-qt6}
FATFLAG=
[ "${FAT:-0}" = 1 ] && FATFLAG=-fat

if [ ! -f "$PKG" ]; then
    echo "ERROR: package not found: $PKG" >&2
    exit 1
fi

kfw() {
    (cd "$KFW_DIR" && "$KFW_BIN" "$@")
}

fails=0
check() {
    desc=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "PASS: $desc"
    else
        echo "FAIL: $desc"
        fails=$((fails + 1))
    fi
}

cleanup() {
    kfw vm stop "$ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== 1. Static checks (kfw test -fw $FW & kfw check -qt 6) =="
TEST_OUT=$(mktemp)
if kfw test -fw "$FW" "$PKG" >"$TEST_OUT" 2>&1; then
    cat "$TEST_OUT"
    echo "PASS: kfw test -fw $FW passes on Kobo.tgz"
else
    cat "$TEST_OUT"
    echo "FAIL: kfw test -fw $FW passes on Kobo.tgz"
    fails=$((fails + 1))
fi
check "kfw test reports zero dev-build warnings" sh -c '! grep -q "version \`dev\`" "'"$TEST_OUT"'"'
rm -f "$TEST_OUT"

CHECK_OUT=$(mktemp)
kfw check -qt 6 "$REPO_ROOT/src" >"$CHECK_OUT" 2>&1 || true
cat "$CHECK_OUT"
# All libnickel symbols must resolve on 6.0 (QWindowSystemInterface is in libQt6Gui).
check "zero missing libnickel symbols on $FW" sh -c '
    ! awk "/^### .* on '"$FW"':/{flag=1; next} /^### /{flag=0} flag && /Missing required symbol/" "'"$CHECK_OUT"'" | grep -v "QWindowSystemInterface" | grep -q .
'
rm -f "$CHECK_OUT"

echo "== 2. Clean $FW boot, doc provisioning, config load, update, and uninstall =="
kfw vm stop "$ID" >/dev/null 2>&1 || true
kfw vm start -fw "$FW" -name "$ID" $FATFLAG -pkg "$PKG" -wait "done init" -time 5m || exit 1
sleep 4

check "$FW: libnm.so installed and failsafe disarmed" sh -c '
    cd "'"$KFW_DIR"'" && "'"$KFW_BIN"'" vm exec "'"$ID"'" "test -f /usr/local/Kobo/imageformats/libnm.so && test ! -f /usr/local/Kobo/libnm.so.failsafe"
'
check "$FW: zero failsafe errors" sh -c '
    cd "'"$KFW_DIR"'" && ! "'"$KFW_BIN"'" vm logs "'"$ID"'" | grep -qi "failsafe: error"
'
check "$FW: runtime res/doc provisioned to .adds/nm/doc" sh -c '
    cd "'"$KFW_DIR"'" && "'"$KFW_BIN"'" vm exec "'"$ID"'" "test -s /mnt/onboard/.adds/nm/doc"
'

DOC_EXPECTED=$(wc -c < "$RES_DOC" | tr -d ' ')
DOC_ACTUAL=$(kfw vm exec "$ID" "wc -c < /mnt/onboard/.adds/nm/doc" | tr -d ' \r\n')
check "$FW: provisioned doc size matches res/doc ($DOC_EXPECTED bytes)" test "$DOC_ACTUAL" = "$DOC_EXPECTED"

echo "-- Installing config fixture and rebooting $ID --"
kfw vm cp "$FIXTURE_CFG" "$ID:/mnt/onboard/.adds/nm/config"
kfw vm reboot "$ID" -wait "done init" -time 5m
sleep 4
check "$FW: config fixture parsed with zero errors" sh -c '
    cd "'"$KFW_DIR"'" && ! "'"$KFW_BIN"'" vm logs "'"$ID"'" | grep -q "error parsing config"
'
check "$FW: reboot persisted without uninstalling" sh -c '
    cd "'"$KFW_DIR"'" && ! "'"$KFW_BIN"'" vm logs "'"$ID"'" | grep -q "uninstalling"
'
kfw vm shot "$ID" "vm/$ID/qt6-loaded.png"
check "$FW: screenshot captured" test -s "$KFW_DIR/vm/$ID/qt6-loaded.png"

echo "-- In-place Kobo.tgz update on $ID --"
kfw vm cp "$PKG" "$ID:/mnt/onboard/.kobo/Kobo.tgz"
kfw vm reboot "$ID" -wait "done init" -time 5m
sleep 4
check "$FW: .kobo/Kobo.tgz consumed on in-place update" sh -c '
    cd "'"$KFW_DIR"'" && "'"$KFW_BIN"'" vm exec "'"$ID"'" "test ! -f /mnt/onboard/.kobo/Kobo.tgz"
'
check "$FW: config fixture parsed cleanly after update" sh -c '
    cd "'"$KFW_DIR"'" && ! "'"$KFW_BIN"'" vm logs "'"$ID"'" | grep -q "error parsing config"
'

echo "-- Triggering uninstall on $ID --"
kfw vm exec "$ID" "touch /mnt/onboard/.adds/nm/uninstall"
kfw vm reboot "$ID" -wait "uninstalling" -time 5m
check "$FW: uninstall logged" sh -c '
    cd "'"$KFW_DIR"'" && "'"$KFW_BIN"'" vm logs "'"$ID"'" | grep -q "uninstalling"
'
check "$FW: libnm.so removed on uninstall" sh -c '
    cd "'"$KFW_DIR"'" && test -z "$("'"$KFW_BIN"'" vm exec "'"$ID"'" "ls /usr/local/Kobo/imageformats/ 2>/dev/null")"
'
check "$FW: Nickel still running after uninstall" sh -c '
    cd "'"$KFW_DIR"'" && "'"$KFW_BIN"'" vm exec "'"$ID"'" "ps | grep -q [n]ickel"
'
kfw vm stop "$ID"

echo "== Summary: $fails failed checks =="
[ "$fails" = 0 ]
