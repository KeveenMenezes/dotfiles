#!/usr/bin/env bash
# Tests for bin/herdr-swap with a fake Cellar, fake herdr binaries (scripts that log their calls) and a fake
# codesign in PATH: the real herdr, its server and ~/.local/share are never touched.
#   bash bin/tests/herdr-swap.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
swap="$here/../herdr-swap"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/herdr-swap-test.XXXXXX")
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
fails=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; sed 's/^/     /' "$tmp/out"; fi; }

export SWAP_LOG="$tmp/calls.log"
export HERDR_SWAP_BIN="$tmp/Cellar/bin/herdr" HERDR_SWAP_BUILDS="$tmp/builds"
export HERDR_SWAP_OFFICIAL="$tmp/herdr-local/herdr-0.9.5-official" HERDR_SWAP_BACKUPS="$tmp/herdr-local"
mkdir -p "$tmp/fakebin" "$tmp/Cellar/bin" "$tmp/builds" "$tmp/herdr-local"
# a herdr binary named $1: logs "<name> <args>"; the handoff and the config check exit HANDOFF_RC / CHECK_RC
fake() {
    printf '#!/bin/bash\necho "%s $*" >>"$SWAP_LOG"\ncase $1 in server) exit ${HANDOFF_RC:-0} ;; config) exit ${CHECK_RC:-0} ;; esac\n' "$1" >"$2"
    chmod 755 "$2"
}
printf '#!/bin/bash\necho "codesign $*" >>"$SWAP_LOG"\n' >"$tmp/fakebin/codesign"
chmod +x "$tmp/fakebin/codesign"
export PATH="$tmp/fakebin:$PATH"

fake old-build "$tmp/builds/herdr-keveen-aaaa"
touch -t 202612010000 "$tmp/builds/herdr-keveen-aaaa"
fake new-build "$tmp/builds/herdr-keveen-bbbb"
fake official "$HERDR_SWAP_OFFICIAL"
fake installed "$tmp/installed.orig"
reset() { # the Cellar as Homebrew leaves it: read-only folder and file, the "installed" binary
    chmod u+w "$tmp/Cellar/bin" 2>/dev/null
    rm -f "$HERDR_SWAP_BIN"
    cp "$tmp/installed.orig" "$HERDR_SWAP_BIN"
    chmod 555 "$tmp/Cellar/bin" "$HERDR_SWAP_BIN"
    rm -f "$HERDR_SWAP_BACKUPS"/herdr-backup-*
    : >"$SWAP_LOG"
}
backups() { ls "$HERDR_SWAP_BACKUPS"/herdr-backup-* 2>/dev/null | wc -l | tr -d ' '; }
is() { cmp -s "$HERDR_SWAP_BIN" "$1"; }
run() { "$swap" "$@" >"$tmp/out" 2>&1; }

# 1. build: the newest build goes in, signed, read-only again; handoff + config check; no backup left
reset
run build
rc=$?
check "build: exit 0" '[[ $rc == 0 ]]'
check "build: the newest build installed" 'is "$tmp/builds/herdr-keveen-bbbb"'
check "build: signed ad hoc" 'grep -qx "codesign --force -s - $HERDR_SWAP_BIN" "$SWAP_LOG"'
check "build: live handoff with the installed path" 'grep -qx "new-build server live-handoff --import-exe $HERDR_SWAP_BIN" "$SWAP_LOG"'
check "build: config check after the handoff" '[[ $(tail -1 "$SWAP_LOG") == "new-build config check" ]]'
check "build: no backup left" '[[ $(backups) == 0 ]]'
check "build: folder and file read-only again" '[[ $(stat -f %Lp "$tmp/Cellar/bin") == 555 && $(stat -f %Lp "$HERDR_SWAP_BIN") == 555 ]]'

# 2. official: installed; the official file stays where it is
reset
run official
check "official: installed, the original kept" '[[ $? == 0 ]] && is "$HERDR_SWAP_OFFICIAL" && [[ -x $HERDR_SWAP_OFFICIAL ]] && [[ $(backups) == 0 ]]'

# 3. the handoff fails: the previous binary goes back, no backup left, exit 1
reset
HANDOFF_RC=1 run build
rc=$?
check "handoff fails: exit 1" '[[ $rc == 1 ]] && grep -q "live handoff failed" "$tmp/out"'
check "handoff fails: previous binary restored" 'is "$tmp/installed.orig"'
check "handoff fails: no config check, no backup left" '! grep -q "config check" "$SWAP_LOG" && [[ $(backups) == 0 ]]'

# 4. only the config check fails: the new binary stays, the backup stays, the way back is printed; going back
#    with it removes it (no leftovers)
reset
CHECK_RC=1 run build
rc=$?
b=$(ls "$HERDR_SWAP_BACKUPS"/herdr-backup-* 2>/dev/null)
check "config check fails: exit 1, new binary in place" '[[ $rc == 1 ]] && is "$tmp/builds/herdr-keveen-bbbb"'
check "config check fails: backup kept with the previous binary" '[[ $(backups) == 1 ]] && cmp -s "$b" "$tmp/installed.orig"'
check "config check fails: says how to go back" 'grep -qF "herdr-swap $b" "$tmp/out"'
sleep 1 # the new backup's name has the time in seconds
run "$b"
check "going back: previous binary in place, no backup left" '[[ $? == 0 ]] && is "$tmp/installed.orig" && [[ $(backups) == 0 ]]'

# 5. already installed: nothing happens
reset
cp "$tmp/installed.orig" "$tmp/same"
run "$tmp/same"
check "same file: nothing swapped" '[[ $? == 0 ]] && grep -q "already installed" "$tmp/out" && [[ ! -s $SWAP_LOG ]] && [[ $(backups) == 0 ]]'

# 6. --dry-run: prints the steps, changes nothing
reset
run build --dry-run
check "dry run: steps printed, nothing changed" '[[ $? == 0 ]] && grep -q "→ codesign" "$tmp/out" && is "$tmp/installed.orig" && [[ ! -s $SWAP_LOG ]] && [[ $(backups) == 0 ]]'

# 7. bad input
reset
run "$tmp/nope"
check "missing file: exit 1, nothing changed" '[[ $? == 1 ]] && is "$tmp/installed.orig"'
run
check "no argument: usage" '[[ $? == 2 ]] && grep -q "herdr-swap \[build" "$tmp/out"'
rm -f "$tmp/builds"/herdr-keveen-*
run build
check "no build: exit 1" '[[ $? == 1 ]] && grep -q "no build in" "$tmp/out"'

((fails == 0)) && echo "all passed" || echo "$fails failed"
((fails == 0))
