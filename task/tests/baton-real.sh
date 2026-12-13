#!/opt/homebrew/bin/bash
# shellcheck disable=SC2001
# Parity of baton with the bash helpers on this machine's real notes (task v2, Fase 2). Read-only on the notes:
# whatever writes runs on copies in a temp folder.
#   - cycle-summary.sh --line/--block/--brief (TASK_BATON=0) vs baton summary, on every task folder of both roots
#   - memory.py vs baton on copies of every TASK.md / EPIC.md (with its LOG.md): rotate --dry-run and lint --brief
#     output, then `log` + `next` (the generated block) give identical files
#   - the reads (2b), through bin/task both ways: status and list (--json, --all, text), the board and the hub rows,
#     stats; the PR lines from the cache only (a copy of ~/.cache/task/pr, so no network and the real cache untouched),
#     the transcripts from a frozen clone (so live sessions do not move the numbers between the two runs)
#
#   task/tests/baton-real.sh <baton binary>      (roots from ~/.config/task/config.sh, or TASK_CONFIG)
set -uo pipefail
DOT=$(cd "$(dirname "$0")/../.." && pwd)
BATON=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
# shellcheck disable=SC1090
source "${TASK_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/task/config.sh}"
ROOTS=("$TASK_ROOT" ${TASK_PERSONAL_ROOT:+"$TASK_PERSONAL_ROOT"})
T=$(mktemp -d "${TMPDIR:-/tmp}/baton-real.XXXXXX")
PASS=0 FAIL=0
trap 'if ((FAIL == 0)); then rm -rf "$T"; echo "── $PASS ok"; else echo "── $PASS ok, $FAIL failed (kept: $T)"; exit 1; fi' EXIT # (a false here would not set the exit code)
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); printf '  \033[31m✗\033[0m %s\n' "$1"; [[ -n ${2:-} ]] && sed 's/^/    /' <<<"$2" | head -15; }
stamp() { sed -E 's/^- [0-9-]{10} [0-9:]{5} parity entry/- STAMP parity entry/'; } # the two writes may straddle a minute
cmp_out() { if [[ $2 == "$3" ]]; then pass; else fail "$1" "$(diff <(echo "$2") <(echo "$3"))"; fi; }

echo "summary on every task folder"
for r in "${ROOTS[@]}"; do
    for d in "$r"/*/; do
        d=${d%/}
        [[ -L $d || ! -f $d/TASK.md ]] && continue
        for m in line block brief; do
            cmp_out "summary --$m ${d/#$HOME/\~}" "$(TASK_BATON=0 bash "$DOT/task/cycle-summary.sh" --$m "$d" 2>&1)" \
                "$("$BATON" summary --$m "$d" 2>&1)"
        done
    done
done
echo "  $PASS ok"

echo "memory on copies of every note"
n=0
for r in "${ROOTS[@]}"; do
    for f in "$r"/*/TASK.md "$r"/_epics/*/EPIC.md; do
        [[ -f $f && ! -L $(dirname "$f") ]] || continue
        n=$((n + 1))
        for side in a b; do
            mkdir -p "$T/$side/$n"
            cp "$f" "$T/$side/$n/"
            [[ -f $(dirname "$f")/LOG.md ]] && cp "$(dirname "$f")/LOG.md" "$T/$side/$n/"
        done
        a="$T/a/$n/$(basename "$f")" b="$T/b/$n/$(basename "$f")" name=${f/#$HOME/\~}
        cmp_out "rotate --dry-run $name" "$(python3 -I "$DOT/task/memory.py" rotate "$a" --dry-run | sed "s#$T/a#X#")" \
            "$("$BATON" rotate "$b" --dry-run | sed "s#$T/b#X#")"
        cmp_out "lint $name" "$(python3 -I "$DOT/task/memory.py" lint "$a" 2>&1 | sed "s#$T/a#X#")" \
            "$("$BATON" lint "$b" 2>&1 | sed "s#$T/b#X#")"
        cmp_out "lint --brief $name" "$(python3 -I "$DOT/task/memory.py" lint --brief "$a" 2>&1 | sed "s#$T/a#X#")" \
            "$("$BATON" lint --brief "$b" 2>&1 | sed "s#$T/b#X#")"
        python3 -I "$DOT/task/memory.py" log "$a" "parity entry" && "$BATON" log "$b" "parity entry"
        block=$'<!-- auto:start: written by task from .task/ (stage, criteria, findings, PR); write your own line above it -->\n- stage build · parity\n<!-- auto:end -->'
        [[ $f == */TASK.md ]] && { python3 -I "$DOT/task/memory.py" next "$a" <<<"$block"; "$BATON" next "$b" <<<"$block"; }
        for x in "$(basename "$f")" LOG.md; do
            [[ -f $T/a/$n/$x || -f $T/b/$n/$x ]] || continue
            cmp_out "log + next: $x of $name" "$(stamp <"$T/a/$n/$x")" "$(stamp <"$T/b/$n/$x")"
        done
    done
done
echo "  $n notes"

echo "reads through bin/task (TASK_BATON=0 vs baton)"
mkdir -p "$T/cache/task"
[[ -d ${XDG_CACHE_HOME:-$HOME/.cache}/task/pr ]] && cp -R "${XDG_CACHE_HOME:-$HOME/.cache}/task/pr" "$T/cache/task/"
idle() { sed -E 's/"idle_s": [0-9]+/"idle_s": N/'; } # seconds since the last transcript write move between the runs
# the transcripts the reads see (stats, idle): a frozen copy-on-write clone, so the sessions running meanwhile (this one
# included) do not change the numbers between the bash run and baton's
CD=() i=0
for d in ${TASK_CLAUDE_DIRS:-$HOME/.claude $HOME/.claude-wiipo}; do
    [[ -d $d/projects ]] || continue
    i=$((i + 1)) && mkdir -p "$T/claude/$i" && cp -Rcp "$d/projects" "$T/claude/$i/" 2>/dev/null || cp -Rp "$d/projects" "$T/claude/$i/"
    CD+=("$T/claude/$i")
done
export TASK_CLAUDE_DIRS="${CD[*]}"
k=$PASS
for c in "status --all --json" "status --json" "status" "status --all --json --pr" "status --pr" "list --all --json" \
    "list --json" "list" "board --once" "board --json --once" "hub --lines" "hub --lines --mode column" \
    "stats --json" "stats"; do
    read -ra argv <<<"$c"
    cmp_out "task $c" \
        "$(XDG_CACHE_HOME=$T/cache TASK_PR_CACHE_ONLY=1 COLUMNS=160 LINES=50 TASK_BATON=0 "$DOT/bin/task" "${argv[@]}" 2>&1 | idle)" \
        "$(XDG_CACHE_HOME=$T/cache TASK_PR_CACHE_ONLY=1 COLUMNS=160 LINES=50 TASK_BATON=1 TASK_BATON_BIN="$BATON" \
            "$DOT/bin/task" "${argv[@]}" 2>&1 | idle)"
done
echo "  $((PASS - k)) ok"
