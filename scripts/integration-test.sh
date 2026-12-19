#!/bin/bash
# Real-phone integration test. NON-DESTRUCTIVE: copies a few files into a temp folder and
# never deletes anything from the phone. Needs: phone plugged in, USB debugging allowed.
#
#   scripts/integration-test.sh            # uses 60 files
#   COUNT=200 scripts/integration-test.sh
set -u
cd "$(dirname "$0")/.."
COUNT=${COUNT:-60}
swift build -q 2>&1 | grep -E "error:" && exit 1
CLI=.build/debug/transfer
DEST=$(mktemp -d "${TMPDIR:-/tmp}/api-integration.XXXXXX")
trap 'rm -rf "$DEST"' EXIT
pass=0; fail=0
check() { if [ "$2" = "ok" ]; then echo "  PASS  $1"; pass=$((pass+1)); else echo "  FAIL  $1 ($2)"; fail=$((fail+1)); fi; }
clean() { tr '\r' '\n' | grep -vE '^\s*[0-9]+/[0-9]+ \('; }

echo "== phone detected"
out=$($CLI devices 2>&1); echo "  $out"; echo "$out" | grep -q connected && check "device connected" ok || { check "device connected" "$out"; exit 1; }

echo "== import $COUNT files"
out=$($CLI import --dest "$DEST" --limit "$COUNT" 2>&1 | clean); echo "$out" | sed 's/^/  /'
n=$(find "$DEST" -type f -not -path '*staging*' | wc -l | tr -d ' ')
[ "$n" = "$COUNT" ] && check "copied $COUNT files" ok || check "copied $COUNT files" "found $n"
[ -z "$(ls -A "$DEST" | grep staging)" ] && check "staging folder removed" ok || check "staging folder removed" "left behind"
echo "$out" | grep -q "MB/s" && check "throughput reported" ok || check "throughput reported" "missing"

echo "== sizes match the phone"
ADB=$(ls .tools/platform-tools/adb 2>/dev/null || command -v adb)
$ADB exec-out "find /sdcard/DCIM/Camera -maxdepth 1 -type f -exec stat -c '%s %n' {} +" 2>/dev/null | sed 's#/sdcard/DCIM/Camera/##' > "$DEST/.phone_sizes"
bad=0; while IFS= read -r f; do nm=$(basename "$f"); a=$(stat -f %z "$f"); b=$(awk -v n="$nm" '{s=$1; $1=""; sub(/^ /,""); if ($0==n) print s}' "$DEST/.phone_sizes"); [ "$a" = "$b" ] || bad=$((bad+1)); done < <(find "$DEST" -type f -not -path '*staging*' -not -name '.phone_sizes')
[ "$bad" = 0 ] && check "every file size equals the phone's" ok || check "every file size equals the phone's" "$bad mismatches"

echo "== idempotent re-run"
out=$($CLI plan --dest "$DEST" 2>&1); echo "$out" | grep "already synced" | sed 's/^/  /'
echo "$out" | grep -q "^Listed.*: $COUNT already synced" && check "re-run sees $COUNT already synced" ok || check "re-run sees $COUNT already synced" "see above"

echo "== checksum mode (different files)"
out=$($CLI import --dest "$DEST" --limit 10 --checksum 2>&1 | clean); echo "$out" | grep Copied | sed 's/^/  /'
echo "$out" | grep -q "Copied 10 files" && check "checksum import of 10 files" ok || check "checksum import of 10 files" "$out"

echo "== kill -9 mid-import, then resume"
K=$(mktemp -d "${TMPDIR:-/tmp}/api-kill.XXXXXX"); trap 'rm -rf "$DEST" "$K"' EXIT
$CLI import --dest "$K" --limit 400 >/dev/null 2>&1 & P=$!
for i in $(seq 1 60); do sleep 0.5; [ "$(find "$K" -type f -not -path '*staging*' 2>/dev/null | wc -l)" -ge 40 ] && break; done
kill -9 $P 2>/dev/null; wait $P 2>/dev/null; sleep 1
placed=$(find "$K" -type f -not -path '*staging*' | wc -l | tr -d ' ')
echo "  killed after $placed files were placed"
bad=0; while IFS= read -r f; do nm=$(basename "$f"); a=$(stat -f %z "$f"); b=$(awk -v n="$nm" '{s=$1; $1=""; sub(/^ /,""); if ($0==n) print s}' "$DEST/.phone_sizes"); [ -z "$b" ] || [ "$a" = "$b" ] || bad=$((bad+1)); done < <(find "$K" -type f -not -path '*staging*')
[ "$bad" = 0 ] && check "no partial file at a final path after kill -9" ok || check "no partial file at a final path after kill -9" "$bad partial"
out=$($CLI import --dest "$K" --limit 400 2>&1 | clean)
[ -z "$(ls -A "$K" | grep staging)" ] && check "resume cleared staging" ok || check "resume cleared staging" "left behind"
echo "$out" | grep -q "already synced" && check "resume skipped completed files" ok || check "resume skipped completed files" "$out"

echo "== thumbnails (browser)"
out=$($CLI thumbs --limit 30 2>&1); echo "$out" | sed 's/^/  /'
echo "$out" | grep -q "photos, cold cache: 30/30" && check "30 of 30 photo thumbnails made" ok || check "30 of 30 photo thumbnails made" "see above"
echo "$out" | grep -q "photos, warm cache: 30/30" && check "second pass served from cache" ok || check "second pass served from cache" "see above"

echo "== drag-out (file promise) of the newest photo, read-only"
swift build -q --product AndroidPhotoImport 2>&1 | grep -E "error:" && exit 1
NEWEST=$($ADB exec-out "ls -t /sdcard/DCIM/Camera | grep -i '\.jpg$' | head -1" | tr -d '\r\n')
P=$(mktemp -d "${TMPDIR:-/tmp}/api-promise.XXXXXX")
out=$(timeout 60 .build/debug/AndroidPhotoImport --selftest-promise "/sdcard/DCIM/Camera/$NEWEST" "$P" 2>&1); echo "$out" | sed 's/^/  /'
echo "$out" | grep -q "^PASS" && check "promise wrote the file with the right size and timestamp" ok || check "promise wrote the file with the right size and timestamp" "see above"
rm -rf "$P"

echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
