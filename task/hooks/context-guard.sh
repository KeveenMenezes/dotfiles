#!/usr/bin/env bash
# UserPromptSubmit hook (all sessions, ~/.claude/settings.json): when the conversation's context passes
# TASK_CTX_LIMIT tokens (default 150k), tells the agent to save what matters to files and to suggest /clear.
# Every message re-reads the whole context, so a long conversation costs more on every turn and ends in lossy
# compactions; TASK.md (and the SessionStart hook) carries a task across a /clear. Reminds again every
# TASK_CTX_STEP tokens (default 50k). Silent on any error: it must never block a prompt.
input=$(cat 2>/dev/null) || exit 0
transcript=$(jq -r '.transcript_path // empty' <<<"$input" 2>/dev/null) || exit 0
session=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)
[[ -f $transcript && -n $session ]] || exit 0
limit=${TASK_CTX_LIMIT:-150000}
step=${TASK_CTX_STEP:-50000}

# context of the last API call = input + cache read + cache write tokens. Only calls after the last
# compaction count: right after /compact the newest usage in the file is still the pre-compaction one.
ctx=$(tail -n 1000 "$transcript" 2>/dev/null | jq -r '
        if (.subtype? == "compact_boundary" or .isCompactSummary? == true) then "reset"
        elif (.message.usage? != null and (.isSidechain? != true)) then .message.usage |
          (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)
        else empty end' 2>/dev/null | awk '$0 == "reset" {v = ""; next} {v = $0} END {print v}')
[[ $ctx =~ ^[0-9]+$ ]] || exit 0

state_dir="${XDG_CACHE_HOME:-$HOME/.cache}/claude-context-guard"
mkdir -p "$state_dir" 2>/dev/null || exit 0
find "$state_dir" -type f -mtime +7 -delete 2>/dev/null
last=$(cat "$state_dir/$session" 2>/dev/null || echo 0)
[[ $last =~ ^[0-9]+$ ]] || last=0
# the context shrank (/compact or /clear in the same session): start counting again
if ((ctx < last)); then
    last=0
    rm -f "$state_dir/$session"
fi
((ctx >= limit)) || exit 0
((ctx >= last + step)) || exit 0
echo "$ctx" >"$state_dir/$session"

dir=${cwd:-$PWD}
while [[ $dir != / && ! -f $dir/TASK.md && ! -f $dir/EPIC.md ]]; do dir=$(dirname "$dir"); done
k=$((ctx / 1000))

# the deterministic half: tell the user through herdr (the agent's half below depends on the model complying)
if [[ ${HERDR_ENV:-} == 1 ]] && command -v herdr >/dev/null; then
    where=$(basename "${cwd:-$PWD}")
    [[ -f $dir/TASK.md || -f $dir/EPIC.md ]] && where=$(basename "$dir")
    herdr notification show "context ${k}k · $where" --body "Large context: once TASK.md is updated, /clear in this pane." \
        --position bottom-right --sound none >/dev/null 2>&1 &
fi

if [[ -f $dir/TASK.md ]]; then
    cat <<MSG
[context guard] This conversation is at ~${k}k tokens of context (limit $((limit / 1000))k); every message re-reads all of it.
Do this first, before answering: update $dir/TASK.md (Decisions, a complete "Next step"; milestones with task log) so the task
can continue from the file alone. Then answer, and end your reply with one line telling the user that this
task's context is large and they can run /clear here (the same agent continues from TASK.md and EPIC.md).
MSG
elif [[ -f $dir/EPIC.md ]]; then
    cat <<MSG
[context guard] This conversation is at ~${k}k tokens of context (limit $((limit / 1000))k); every message re-reads all of it.
Do this first, before answering: record shared decisions and the current plan in $dir/EPIC.md. Then answer,
and end your reply with one line telling the user the controller's context is large and they can run /clear
here (it continues from EPIC.md and task status).
MSG
else
    cat <<MSG
[context guard] This conversation is at ~${k}k tokens of context (limit $((limit / 1000))k); every message re-reads all of it.
Answer, then end your reply with one line telling the user the context is large: what still matters should go
to the right TASK.md (or memory), and the next topic should start in a fresh session or after /clear.
MSG
fi
exit 0
