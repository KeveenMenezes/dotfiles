#!/usr/bin/env bash
# Tests for bin/orphan-check with real orphans (ppid 1) that mimic each kind, plus look-alikes it must leave alone.
# Every process here carries a token and orphan-check runs with ORPHAN_CHECK_MATCH=token, so the real orphans on
# the machine are never listed nor stopped by the test.
#   bash bin/tests/orphan-check.test.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
check="$here/../orphan-check"
uid=$(id -u)
tok="oc$$x$RANDOM"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/$tok.XXXXXX")
fails=0
export XDG_CACHE_HOME="$tmp/cache" ORPHAN_CHECK_MATCH=$tok
# run from a Claude session, the fixtures would inherit its id; each case sets the session it means
unset CLAUDE_CODE_SESSION_ID CLAUDE_PID
mkdir -p "$XDG_CACHE_HOME/wiipo-tunnel"

ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
cleanup() { pkill -KILL -f "$tok" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

# a stand-in for wiipo-tunnel: writes its pid, then loops like the old keepalive
cat >"$tmp/wiipo-tunnel" <<'EOF'
echo $$ >"$PIDFILE"
while :; do sleep 0.2; done
EOF
# orphan: started from a subshell that exits at once, so launchd (pid 1) adopts it
orphan() { (PIDFILE=$1 "${@:2}" >/dev/null 2>&1 </dev/null &); }
pid_in() { local i; for ((i = 0; i < 30; i++)); do [[ -s $1 ]] && { cat "$1"; return; }; sleep 0.1; done; }

# 1. tunnel keepalive left behind (not in a pid file)
orphan "$tmp/keepalive.pid" bash "$tmp/wiipo-tunnel" __run "sql$tok"
keepalive=$(pid_in "$tmp/keepalive.pid")
# 2. the tunnel itself: also ppid 1 (nohup … &), but it is the one in its pid file
orphan "$tmp/tunnel.pid" bash "$tmp/wiipo-tunnel" __run "pg$tok"
tunnel=$(pid_in "$tmp/tunnel.pid")
cp "$tmp/tunnel.pid" "$XDG_CACHE_HOME/wiipo-tunnel/pg$tok.pid"
# Claude sessions: a fake registry (ORPHAN_CHECK_SESSIONS) where only $live_sid is held by a live "claude"
dead_sid=$(uuidgen | tr A-Z a-z) live_sid=$(uuidgen | tr A-Z a-z) env_sid=$(uuidgen | tr A-Z a-z)
export ORPHAN_CHECK_SESSIONS="$tmp/sessions"
mkdir -p "$ORPHAN_CHECK_SESSIONS"
orphan "$tmp/holder.pid" bash -c 'echo $$ >"$PIDFILE"; while :; do sleep 0.2; done' "fake-claude-$tok"
holder=$(pid_in "$tmp/holder.pid")
printf '{"pid":%s,"sessionId":"%s","kind":"interactive"}\n' "$holder" "$live_sid" >"$ORPHAN_CHECK_SESSIONS/$holder.json"
# a dead claude left its entry behind: a dead pid does not keep the session alive
printf '{"pid":%s,"sessionId":"%s"}\n' 99999999 "$dead_sid" >"$ORPHAN_CHECK_SESSIONS/99999999.json"
loop='echo $$ >"$PIDFILE"; trap "" TERM; while :; do sleep 0.2; done'
# 3. a TERM-proof loop of a session that is over (the 14/12 case): its temp dir path names the session
orphan "$tmp/claude.pid" bash -c "$loop" "/private/tmp/claude-$uid/-proj-$tok/$dead_sid/tasks/loop"
claude=$(pid_in "$tmp/claude.pid")
# 4. the same from a LIVE session (a job it put in the background): never touched
orphan "$tmp/livejob.pid" bash -c "$loop" "/private/tmp/claude-$uid/-proj-$tok/$live_sid/tasks/loop"
livejob=$(pid_in "$tmp/livejob.pid")
# 5. a scratchpad loop whose session cannot be told (no UUID anywhere): never touched
orphan "$tmp/unknown.pid" bash -c "$loop" "/private/tmp/claude-$uid/s/$tok/scratchpad/loop"
unknown=$(pid_in "$tmp/unknown.pid")
# 6. its session only in the environment (a non-Apple binary, so ps -E can read it): the Homebrew bash
envjob=""
if [[ -x /opt/homebrew/bin/bash ]]; then
    orphan "$tmp/env.pid" env CLAUDE_CODE_SESSION_ID="$env_sid" /opt/homebrew/bin/bash -c "$loop" "/private/tmp/claude-$uid/s/$tok/env/loop"
    envjob=$(pid_in "$tmp/env.pid")
    grep -q "CLAUDE_CODE_SESSION_ID=$env_sid" <<<"$(ps -E -ww -o command= -p "$envjob")" || { echo "skip: environment of $envjob not readable"; kill -9 "$envjob"; envjob=""; }
fi
# 7. an orphan of no known kind: never touched
orphan "$tmp/other.pid" bash -c 'echo $$ >"$PIDFILE"; while :; do sleep 0.2; done' "other-$tok"
other=$(pid_in "$tmp/other.pid")

for v in keepalive tunnel holder claude livejob unknown other ${envjob:+envjob}; do
    p=${!v}
    if [[ -z $p || $(ps -o ppid= -p "$p" | tr -d ' ') != 1 ]]; then echo "setup: $v is not an orphan (pid '$p')"; exit 1; fi
done
sleep 1 # ps ages are whole seconds

# report only, with the real 6 h threshold: the young Claude loop is not listed yet
out=$(ORPHAN_CHECK_TUNNEL_AGE=0 "$check")
rc=$?
[[ $rc -eq 1 ]] || fail "report: exit $rc, want 1"
grep -q "orphan $keepalive .* tunnel " <<<"$out" && ok "report: keepalive listed as tunnel" || fail "report: keepalive missing: $out"
grep -q "orphan $tunnel " <<<"$out" && fail "report: tunnel of the pid file listed" || ok "report: tunnel of the pid file left out"
grep -q "orphan $claude " <<<"$out" && fail "report: young Claude loop listed" || ok "report: Claude loop younger than 6 h left out"
grep -q "orphan $other " <<<"$out" && fail "report: unknown orphan listed" || ok "report: orphan of no known kind left out"
kill -0 "$keepalive" 2>/dev/null && ok "report: nothing stopped" || fail "report only stopped the keepalive"

# the tunnel age guard: a fresh keepalive waits for the next round
out=$(ORPHAN_CHECK_TUNNEL_AGE=3600 "$check")
[[ $? -eq 0 && -z $out ]] && ok "report: young keepalive not listed (TUNNEL_AGE)" || fail "report with TUNNEL_AGE=3600: $out"

# --kill with no age limit: the keepalive and the dead session's loops go, the rest stays
want=2; [[ -n $envjob ]] && want=3
out=$(ORPHAN_CHECK_TUNNEL_AGE=0 ORPHAN_CHECK_CLAUDE_AGE=0 "$check" --kill)
rc=$?
grep -q "orphan $claude .* claude " <<<"$out" && ok "kill: dead session's loop listed as claude" || fail "kill: dead session's loop missing: $out"
grep -q "sending KILL: .*$claude" <<<"$out" && ok "kill: TERM-proof loop got KILL" || fail "kill: no KILL for the loop: $out"
grep -q "stopped $want orphan" <<<"$out" && ok "kill: reports $want stopped" || fail "kill: summary (want $want): $out"
for v in livejob unknown holder; do
    grep -q "orphan ${!v} " <<<"$out" && fail "kill: listed $v"
done
kill -0 "$keepalive" 2>/dev/null && fail "kill: keepalive alive" || ok "kill: keepalive gone"
kill -0 "$claude" 2>/dev/null && fail "kill: dead session's loop alive" || ok "kill: dead session's loop gone"
if [[ -n $envjob ]]; then kill -0 "$envjob" 2>/dev/null && fail "kill: loop of a dead session (from its environment) alive" || ok "kill: loop of a dead session found by its environment gone"; fi
kill -0 "$livejob" 2>/dev/null && ok "kill: live session's background job alive" || fail "kill: stopped a LIVE session's job"
kill -0 "$unknown" 2>/dev/null && ok "kill: loop of an unknown session alive" || fail "kill: stopped a loop whose session is unknown"
kill -0 "$tunnel" 2>/dev/null && ok "kill: tunnel of the pid file alive" || fail "kill: stopped the tunnel of the pid file"
kill -0 "$other" 2>/dev/null && ok "kill: orphan of no known kind alive" || fail "kill: stopped an orphan of no known kind"

# the session ends (its claude is gone): next round its job goes too
kill -9 "$holder"
sleep 0.3
out=$(ORPHAN_CHECK_TUNNEL_AGE=0 ORPHAN_CHECK_CLAUDE_AGE=0 "$check" --kill)
grep -q "orphan $livejob .* claude " <<<"$out" && ! kill -0 "$livejob" 2>/dev/null && ok "kill: once its session ends, the job goes" || fail "kill after the session ended: $out"
kill -0 "$unknown" 2>/dev/null && ok "kill: unknown-session loop still alive" || fail "kill: stopped the unknown-session loop"
kill -9 "$unknown" 2>/dev/null
sleep 0.5
# the sleeps the stopped loops were running must not be left behind (the control orphan's own sleeps are its children)
left=$(ps -axo pid=,ppid=,command= | awk '$2 == 1 && $3 == "sleep" && $4 == "0.2" {print $1}')
[[ -z $left ]] && ok "kill: no orphaned sleep children" || fail "kill: orphaned children left: $left"

# nothing left of a known kind: exit 0, silent
out=$(ORPHAN_CHECK_TUNNEL_AGE=0 ORPHAN_CHECK_CLAUDE_AGE=0 "$check")
[[ $? -eq 0 && -z $out ]] && ok "after kill: exit 0, no output" || fail "after kill: $out"

echo
if ((fails)); then echo "$fails failed"; exit 1; fi
echo "all passed"
