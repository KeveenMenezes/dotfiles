#!/usr/bin/env bash
# Tests for bin/kb-ota's record of what each half runs (firmware/build.json, ~/.cache/kb-ota/flashed.json).
# Runs offline in a temporary HOME: a fake Bluetooth sender (the compiled helper's cache path), a fake gh on the
# PATH and a tiny valid .uf2 — no keyboard, no network, the real ~/.cache and ~/Downloads untouched.
#   bash bin/tests/kb-ota.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
kbota="$here/../kb-ota"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/kb-ota-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }

export HOME="$tmp/home"
unset KB_OTA_FLASHED KB_OTA_LEFT_ID KB_OTA_RIGHT_ID
fw="$HOME/Downloads/firmware-crosses/firmware"
mkdir -p "$fw" "$HOME/.cache/kb-ota" "$HOME/.config/kb-ota" "$tmp/bin" "$tmp/ci"

# A minimal image kb-ota accepts: at 0x26000, stack pointer in RAM, reset handler inside the image.
uf2() {
    python3 - "$1" <<'PY'
import struct, sys
data = struct.pack("<II", 0x20001000, 0x26009) + b"\x00" * 248
blk = struct.pack("<8I", 0x0A324655, 0x9E5D5157, 0x2000, 0x26000, 256, 0, 1, 0xADA52840) + data
blk += b"\x00" * (508 - len(blk)) + struct.pack("<I", 0x0AB16F30)
open(sys.argv[1], "wb").write(blk)
PY
}
for side in left right; do uf2 "$tmp/ci/crosses_${side}-nice_nano_v2-zmk.uf2"; done

# The Bluetooth sender: kb-ota uses the cached binary while it is newer than kb-ota-ble.swift.
cat >"$HOME/.cache/kb-ota/kb-ota-ble" <<'SH'
#!/bin/sh
echo "$@" >>"$HOME/helper.log"
exit "${FAKE_RC:-0}"
SH
chmod +x "$HOME/.cache/kb-ota/kb-ota-ble"
touch -t 209901010000 "$HOME/.cache/kb-ota/kb-ota-ble"

# gh: one green run, whose artifacts are the two .uf2 above.
sha=0123456789abcdef0123456789abcdef01234567
cat >"$tmp/bin/gh" <<SH
#!/bin/sh
case "\$1 \$2" in
"run list") echo '[{"databaseId": 42, "headSha": "$sha", "createdAt": "2026-12-20T09:30:00Z", "displayTitle": "keymap: x"}]' ;;
"run download") shift 2; while [ \$# -gt 0 ]; do [ "\$1" = -D ] && d=\$2; shift; done
    mkdir -p "\$d/firmware" && cp "$tmp/ci/"*.uf2 "\$d/firmware/" ;;
*) echo "fake gh: \$*" >&2; exit 1 ;;
esac
SH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

flashed="$HOME/.cache/kb-ota/flashed.json"
field() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); r=d.get(sys.argv[2]); print("absent" if r is None else r.get(sys.argv[3]))' "${3:-$flashed}" "$1" "$2"; }

# fetch writes build.json with the commit whose CI built the .uf2
"$kbota" fetch 2>/dev/null || fail "fetch"
[ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sha"])' "$fw/build.json" 2>/dev/null)" = "$sha" ] \
    && ok "fetch writes build.json with the CI sha" || fail "build.json: $(cat "$fw/build.json" 2>&1)"

# a finished send records the half with the build's sha; the other half stays unrecorded
"$kbota" send right --scan 1 2>/dev/null || fail "send right"
[ "$(field right sha)" = "$sha" ] && ok "send right records the build sha" || fail "right sha: $(field right sha)"
[ "$(field right built_at)" = "2026-12-20T09:30:00Z" ] && ok "send records the build time" || fail "built_at: $(field right built_at)"
[ "$(field left sha)" = absent ] && ok "the other half is left alone" || fail "left: $(field left sha)"

# a send the half did not finish records nothing
FAKE_RC=1 "$kbota" send left --scan 1 2>/dev/null && fail "failed send exited 0"
[ "$(field left sha)" = absent ] && ok "a failed send records nothing" || fail "left after failure: $(field left sha)"

# a package given with --zip: unknown commit (null), never a stale sha
"$kbota" package left --out "$tmp/pkg" >/dev/null || fail "package"
"$kbota" send left --zip "$tmp/pkg/crosses_left-ota.zip" --scan 1 2>/dev/null || fail "send --zip"
[ "$(field left sha)" = None ] && ok "send --zip records an unknown sha" || fail "left --zip: $(field left sha)"

# both halves known: send both records both
echo '{"left": "L-ID", "right": "R-ID"}' >"$HOME/.config/kb-ota/halves.json"
"$kbota" send both --scan 1 2>/dev/null || fail "send both"
[ "$(field left sha)" = "$sha" ] && [ "$(field right sha)" = "$sha" ] && ok "send both records both halves" \
    || fail "both: $(field left sha) $(field right sha)"

# a .uf2 replaced by hand after the fetch: its commit is unknown
sleep 1 && touch "$fw/crosses_right-nice_nano_v2-zmk.uf2"
"$kbota" send right --scan 1 2>/dev/null || fail "send right (replaced uf2)"
[ "$(field right sha)" = None ] && ok "a .uf2 newer than build.json records an unknown sha" || fail "replaced: $(field right sha)"

# flashed --set: by hand, a sha or (without one) the downloaded build's
"$kbota" flashed --set ABC1234 left >/dev/null || fail "flashed --set SHA"
[ "$(field left sha)" = abc1234 ] && [ "$(field left source)" = manual ] && ok "flashed --set SHA left" \
    || fail "--set: $(field left sha) $(field left source)"
"$kbota" flashed | grep -q "left : abc1234" && ok "flashed shows the record" || fail "flashed: $("$kbota" flashed)"
touch "$fw/build.json"
"$kbota" flashed --set >/dev/null || fail "flashed --set (build)"
[ "$(field left sha)" = "$sha" ] && [ "$(field right sha)" = "$sha" ] && ok "flashed --set takes the build's sha for both" \
    || fail "--set build: $(field left sha) $(field right sha)"
"$kbota" flashed --set nothex 2>/dev/null && fail "a non-sha accepted" || ok "flashed --set refuses a non-sha"

# KB_OTA_FLASHED: another file
KB_OTA_FLASHED="$tmp/other.json" "$kbota" flashed --set 1234567 right >/dev/null
[ "$(field right sha "$tmp/other.json")" = 1234567 ] && ok "KB_OTA_FLASHED picks the file" || fail "KB_OTA_FLASHED"

[ "$(wc -l <"$HOME/helper.log")" -ge 5 ] || fail "the fake sender was not used: $(cat "$HOME/helper.log" 2>&1)"
[ "$fails" -eq 0 ] && echo "all kb-ota tests passed" || { echo "$fails failure(s)"; exit 1; }
