#!/usr/bin/env bash
# Claude Code hook (SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PermissionRequest, Notification, Stop,
# SessionEnd): passes the event on stdin to `baton hook agent-state`, which keeps the agent's status (working, idle,
# blocked) and session in baton's agent registry, read by status, list and watch when the multiplexer is tmux or
# none (baton ADR 0008). Never fails the session: without baton, or with an older one, it does nothing.
[[ ${TASK_BATON:-} == 0 ]] && exit 0
b=${TASK_BATON_BIN:-baton}
command -v "$b" >/dev/null 2>&1 || exit 0
"$b" hook agent-state 2>/dev/null
exit 0
