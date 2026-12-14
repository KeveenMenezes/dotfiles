#!/usr/bin/env bash
# Tests for bin/wiipo-tunnel's process hygiene: no keepalive survives its tunnel.
# Runs offline: a temporary config and fake aws / nc / session-manager-plugin on the PATH (no AWS, no network).
#   bash bin/tests/wiipo-tunnel.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tunnel=${WIIPO_TUNNEL_BIN:-$here/../wiipo-tunnel} # WIIPO_TUNNEL_BIN: run the tests against another copy
fake=$(mktemp -d "${TMPDIR:-/tmp}/wiipo-tunnel-test.XXXXXX")
name="t$$x$RANDOM" port=$((40000 + RANDOM % 20000))
fails=0

export XDG_CONFIG_HOME="$fake/config" XDG_CACHE_HOME="$fake/cache" WIIPO_TUNNEL_KEEPALIVE=1 FAKE="$fake"
unset AWS_PROFILE
mkdir -p "$fake/bin" "$XDG_CONFIG_HOME/wiipo-tunnel"
printf 'PROFILE=fake\nTARGET=i-0fake\ntunnel.%s=db.invalid 1433 %s\n' "$name" "$port" >"$XDG_CONFIG_HOME/wiipo-tunnel/config"

# aws: sts succeeds while $FAKE/login exists; start-session "opens" the port until it is killed,
# or fails at once without a login
cat >"$fake/bin/aws" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
"sts get-caller-identity") [[ -e $FAKE/login ]] ;;
"ssm start-session")
    [[ -e $FAKE/login ]] || exit 254
    all="$*" port=${all##*localPortNumber=}
    echo $$ >>"$FAKE/sessions"
    touch "$FAKE/open-$port"
    trap 'rm -f "$FAKE/open-$port"; exit 0' TERM
    sleep 300 & wait
    rm -f "$FAKE/open-$port"
    ;;
"sso login") touch "$FAKE/login" ;;
*) exit 2 ;;
esac
EOF
# nc -z -G 1 127.0.0.1 PORT: open while the fake session holds it
cat >"$fake/bin/nc" <<'EOF'
#!/usr/bin/env bash
[[ -e $FAKE/open-${!#} ]]
EOF
printf '#!/bin/sh\nexit 0\n' >"$fake/bin/session-manager-plugin"
chmod +x "$fake/bin/"*
export PATH="$fake/bin:$PATH"

procs() { pgrep -f "__run $name\$" || true; }
cleanup() {
    pkill -f "__run $name\$" 2>/dev/null
    [[ -e $fake/sessions ]] && while read -r p; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done <"$fake/sessions"
    rm -rf "$fake"
}
trap cleanup EXIT

ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
# waits up to $2 seconds for no __run process of the test tunnel
gone_within() { local i; for ((i = 0; i < $1 * 10; i++)); do [[ -z $(procs) ]] && return 0; sleep 0.1; done; return 1; }

# 1. expired login: run stops with exit 1 and its keepalive goes with it
rm -f "$fake/login"
"$tunnel" __run "$name" >/dev/null 2>&1
rc=$?
if [[ $rc -eq 1 ]] && gone_within 1; then ok "expired login: run exits 1, nothing left"; else fail "expired login: rc=$rc, left: $(procs | xargs)"; fi

# 2. SIGKILL on run: the keepalive notices within one interval (1 s here)
touch "$fake/login"
"$tunnel" __run "$name" >/dev/null 2>&1 &
run_pid=$!
for _ in $(seq 1 30); do [[ -e $fake/open-$port ]] && break; sleep 0.1; done
[[ $(procs | wc -l) -ge 2 ]] || fail "SIGKILL: keepalive not started (procs: $(procs | xargs))"
kill -9 "$run_pid"
wait "$run_pid" 2>/dev/null
if gone_within 3; then ok "SIGKILL on run: keepalive gone"; else fail "SIGKILL on run: left: $(procs | xargs)"; fi
cleanup_sessions() { [[ -e $fake/sessions ]] && while read -r p; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done <"$fake/sessions"; rm -f "$fake/sessions" "$fake/open-$port"; }
cleanup_sessions

# 3. TERM on run (what down sends): everything goes, the session included
"$tunnel" __run "$name" >/dev/null 2>&1 &
run_pid=$!
for _ in $(seq 1 30); do [[ -e $fake/open-$port ]] && break; sleep 0.1; done
kill -TERM "$run_pid"
if gone_within 3; then ok "TERM on run: nothing left"; else fail "TERM on run: left: $(procs | xargs)"; fi
cleanup_sessions

# 4. up / status / down: opens, reports, closes; no process and no pid file afterwards
out=$("$tunnel" up "$name" 2>&1)
if [[ $out == *"open on 127.0.0.1:$port"* && -e $XDG_CACHE_HOME/wiipo-tunnel/$name.pid ]]; then ok "up: open, pid file written"; else fail "up: $out"; fi
st=$("$tunnel" status | grep "^$name ")
[[ $st == *open* ]] && ok "status: open" || fail "status after up: $st"
out=$("$tunnel" down "$name" 2>&1)
if [[ $out == "$name: closed" ]] && gone_within 3 && [[ ! -e $XDG_CACHE_HOME/wiipo-tunnel/$name.pid ]]; then
    ok "down: closed, nothing left, pid file removed"
else
    fail "down: $out; left: $(procs | xargs); pid file: $(ls "$XDG_CACHE_HOME/wiipo-tunnel/")"
fi
st=$("$tunnel" status | grep "^$name ")
[[ $st == *closed* ]] && ok "status: closed" || fail "status after down: $st"

echo
if ((fails)); then echo "$fails failed"; exit 1; fi
echo "all passed"
