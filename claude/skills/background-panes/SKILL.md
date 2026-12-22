---
name: background-panes
description: How the live panes for background work (Bash in the background, Monitor, subagents) behave inside Herdr. A hook opens and closes them by itself; read this only to check on them, change them or fix them.
---

# Follow-up panes for background work

The hook `claude/hooks/auto-panes.sh` (PostToolUse) gives every background Bash, Monitor and subagent a live pane.
**There is nothing to call:** launch the work as usual, add no end marker, don't open or close panes, don't mention them.

- **Not for apps the user asked to run by hand** (servers, front ends): run-panes.
- Only work that outlives 10 s gets a pane. What a subagent launches doesn't: the subagent's own pane shows it.
- At most 4 panes in the tab besides the user's; beyond that, the last one becomes a dashboard with a row per task.
- Inside a task (`baton bg`), the panes go to the task's bg tab; `BG_IN_TAB=1` keeps them next to the caller.
- A finished task holds its pane (✓ and ■ stopped 60 s, ✗ 5 min); then the pane takes the next task from the dashboard,
  or closes. It never closes while focused, except by hand. While its
  tab has a zoomed pane, nothing opens or closes there (herdr would undo the zoom). When the Claude session ends, its panes close.
- In a pipeline, start with `set -o pipefail;`, so ✗ reflects the real failure.

## By hand
`S=~/.claude/skills/background-panes`; `D=<session dir>/bg-panes`, beside the `tasks/` folder of the output files.

- `bash $S/bg-pool.sh status $D`: one line per task and the pool occupancy. `count`: panes taken in the tab.
- `bash $S/bg-pool.sh add $D '<label>' <file>`: follow a file the hook doesn't know (end it with `echo "__EXIT__ $?"`).
- `bash $S/bg-pool.sh close $D`: close this session's panes now.
- One frame without a pane: `MONITOR_ONCE=1 COLUMNS=80 LINES=20 bash $S/bg-monitor.sh '<label>' <file>` (or `--dashboard $D`).
- Limits at the top of `bg-lib.sh`. Tests: `bash claude/hooks/test.sh` in the dotfiles.
