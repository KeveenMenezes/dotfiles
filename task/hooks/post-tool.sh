#!/usr/bin/env bash
# PostToolUse hook for task folders (bin/task writes it into <folder>/.claude/settings.json, matcher
# Bash|Edit|Write|MultiEdit). It writes what code can see, so the agent does not run `task log` / `task lint`:
#   Bash, after it succeeded (Claude Code runs PostToolUse only then):
#     git push           → "pushed <repo> <branch> @<sha>"           (not on --dry-run / "Everything up-to-date")
#     gh pr create       → "PR opened: <url>"                         (the URL from its output)
#     a test run         → "tests green in <repo> @<sha>: <command>"  (npm/pnpm/yarn/bun test, pytest, go test, cargo
#                          test, dotnet test, rspec, jest, vitest, make test|check, *e2e.sh, *unit.sh; not when its
#                          output shows a failure, as `… | tail` exits 0)
#     the same line twice in a row (per kind) is written once: .task/autolog.json keeps the last one.
#   Edit/Write/MultiEdit of the task's note (TASK.md, or <id>.md in the notes vault): the Log rotation, the generated Next step block and the size check
#     (memory.py rotate / next / lint --brief); over the limit the agent gets one short line (additionalContext).
# Outside task folders, on any other tool or on any error it does nothing: a hook must never break a session.
set -uo pipefail
input=$(cat || true)
[[ ${TASK_POST_HOOK:-on} == off ]] && exit 0
lib="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."
mem() { # memory.py's commands through baton when it is in PATH (task/baton.sh); TASK_BATON=0 keeps memory.py
    if [[ ${TASK_BATON:-} != 0 ]] && command -v "${TASK_BATON_BIN:-baton}" >/dev/null 2>&1; then
        "${TASK_BATON_BIN:-baton}" "$@"
    else python3 -I "$lib/memory.py" "$@"; fi
}
q() { jq -r "$1 // empty" <<<"$input" 2>/dev/null; }
tool=$(q .tool_name)
cwd=$(q .cwd)
cwd=${cwd:-$PWD}
# shellcheck source=note.sh
. "$lib/hooks/note.sh"
hook_note "$cwd" || exit 0
md=$HOOK_NOTE
hook_is_epic "$md" && exit 0
dir=${md%/*} # the note's folder (.task/ is there in both layouts); the code folder is $HOOK_CODE
[[ -d $dir/.task ]] || exit 0

log_once() { # kind text: a Log line, unless it is the last one written for this kind
    local kind=$1 text=$2 f="$dir/.task/autolog.json" last
    last=$(jq -r --arg k "$kind" '.[$k] // empty' "$f" 2>/dev/null || true)
    [[ $last == "$text" ]] && return 0
    mem log "$md" "$text" >/dev/null 2>&1 || return 0
    local tmp
    tmp=$(mktemp "$dir/.task/.autolog.XXXXXX") || return 0
    { jq --arg k "$kind" --arg t "$text" '.[$k] = $t' "$f" 2>/dev/null || jq -n --arg k "$kind" --arg t "$text" '{($k): $t}'; } >"$tmp" &&
        mv -f "$tmp" "$f"
}

# mask command: the separators (; & | ( and newlines) inside quotes and heredoc bodies, and the quotes in a heredoc
# body, become control characters, so text that only mentions a command ("make check (go test …)" in an argument, a
# heredoc that writes "go test" into a file) is not in command position; unmask turns them back for display. Without
# perl the command stays as it is.
mask() {
    perl -0777 -pe 'sub mk { my $s = shift; $s =~ tr/;&|(\n\x27"/\x1a-\x1f\x19/; $s }
        s{(<<-?[ \t]*([\x27"]?)(\w+)\2[^\n]*)(\n.*?\n[ \t]*\3[ \t]*)(?=\n|\z)}{$1 . mk($4)}gse;
        s{(\x27[^\x27]*\x27|"(?:[^"\\]|\\.)*")}{mk($1)}gse' <<<"$1" 2>/dev/null || printf '%s\n' "$1"
}
unmask() { tr '\032\033\034\035\036\037\031' ';&|(\n\047"'; }

repo_of() { # command -> the repository it ran in: `git -C <dir>` or a leading `cd <dir> &&`, else the session's folder
    local c=$1 d=$cwd
    if [[ $c =~ git[[:space:]]+-C[[:space:]]+([^[:space:];&|]+) ]] || [[ $c =~ ^[[:space:]]*cd[[:space:]]+([^[:space:];&|]+) ]]; then
        d=${BASH_REMATCH[1]}
        d=${d//\"/} d=${d//\'/} d=${d/#\~/$HOME}
        [[ $d == /* ]] || d="$cwd/$d"
    fi
    git -C "$d" rev-parse --show-toplevel 2>/dev/null
}

case $tool in
Bash)
    cmd=$(q .tool_input.command)
    raw=$cmd
    cmd=$(mask "$raw")
    out="$(q .tool_response.stdout)"$'\n'"$(q .tool_response.stderr)"
    [[ $(q .tool_response.interrupted) == true ]] && exit 0
    # git push (command position: start, after ; & | ( or a newline)
    if [[ $cmd =~ (^|[\;\&\|\(]|$'\n')[[:space:]]*git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+push([[:space:]]|$) ]] &&
        ! [[ $cmd =~ push[^\;\&\|]*(--dry-run|[[:space:]]-n([[:space:]]|$)) ]] && ! grep -q 'Everything up-to-date' <<<"$out"; then
        if top=$(repo_of "$raw") && [[ -n $top ]]; then
            log_once push "pushed $(basename "$top") $(git -C "$top" branch --show-current 2>/dev/null) @$(git -C "$top" rev-parse --short HEAD 2>/dev/null)"
        fi
    fi
    # gh pr create
    if [[ $cmd =~ (^|[\;\&\|\(]|$'\n')[[:space:]]*gh[[:space:]]+pr[[:space:]]+create ]]; then
        url=$(grep -oE 'https://[^[:space:]]+/pull/[0-9]+' <<<"$out" | tail -1)
        [[ -n $url ]] && log_once pr "PR opened: $url"
    fi
    # a green test run
    tool_re='((npm|pnpm|yarn|bun)([[:space:]]+run)?[[:space:]]+test|(python3?[[:space:]]+-m[[:space:]]+)?pytest|go[[:space:]]+test|cargo[[:space:]]+test|dotnet[[:space:]]+test|(bundle[[:space:]]+exec[[:space:]]+)?rspec|(npx[[:space:]]+)?(jest|vitest)|make[[:space:]]+(test|check)|(bash[[:space:]]+)?[^[:space:];&|]*(e2e|unit)\.sh)([[:space:]]|$)'
    test_re='(^|[;&|(]|'$'\n'')[[:space:]]*([A-Z_][A-Z0-9_]*=[^[:space:]]*[[:space:]]+)*'$tool_re
    if [[ $cmd =~ $test_re ]]; then
        fail_re='(^|[[:space:]])(FAIL|FAILED)([[:space:]:]|$)|(^|[^0-9])[1-9][0-9]* (failed|failing|failures?)|^not ok|--- FAIL|Failed: *[1-9]'
        if ! grep -qE "$fail_re" <<<"$out"; then
            # the segment (up to the next ; & | or newline) that runs the tests, from the test command on (its variables
            # included; after a `(` as in `x=$(go test ./...)`, what test_re accepts), at most 100 characters
            run=$(tr ';&|\n' '\n\n\n\n' <<<"$cmd" | TOOL_RE=$tool_re perl -ne 'if (/(?:^|\()[[:space:]]*((?:[A-Z_][A-Z0-9_]*=[^[:space:]]*[[:space:]]+)*$ENV{TOOL_RE}.*)/) { print "$1\n"; exit }' |
                unmask | sed -E 's/[[:space:]]+[0-9]*>+[^[:space:]]*//g; s/[[:space:])]+$//' | tr -s '[:space:]' ' ' | cut -c1-100)
            [[ -n $run ]] || run=$(head -1 <<<"$raw" | cut -c1-100) # never a line without its command (no perl)
            if top=$(repo_of "$raw") && [[ -n $top ]]; then
                log_once test "tests green in $(basename "$top") @$(git -C "$top" rev-parse --short HEAD 2>/dev/null): $run"
            else
                log_once test "tests green: $run"
            fi
        fi
    fi
    ;;
Edit | Write | MultiEdit)
    f=$(q .tool_input.file_path)
    [[ -n $f ]] || exit 0
    [[ $f == /* ]] || f="$cwd/$f"
    [[ $(cd "$(dirname "$f")" 2>/dev/null && pwd -P)/$(basename "$f") == "$(cd "$dir" && pwd -P)/${md##*/}" ]] || exit 0
    mem rotate "$md" >/dev/null 2>&1 || true
    if [[ -s $dir/.task/state.json ]]; then
        bash "$lib/cycle-summary.sh" --block "$dir" 2>/dev/null | mem next "$md" 2>/dev/null || true
    fi
    lint=$(mem lint --brief "$md" 2>/dev/null | head -1 || true)
    [[ -n $lint ]] && jq -n --arg c "$lint. Move long sections (PR reviews, inventories) to analises/<topic>.md with a one-line link; keep Next step short." \
        '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $c}}'
    ;;
esac
exit 0
