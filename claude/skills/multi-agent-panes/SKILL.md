---
name: multi-agent-panes
description: Use when the user asks to run work with multi-agents, parallel tracks or "controller + subagents" — e.g. "run this in 3 tracks", "split it across subagents", "multi-agent on these tasks". One subagent per track in its own worktree; the live panes open by themselves.
---

# Multi-agent tracks

1. **Launch:** one Agent call per track, all in the same message, with `isolation: "worktree"` and a short `description`
   (it becomes the pane's title, e.g. `Track A · billing`).
2. **Panes:** inside Herdr the auto-panes hook opens one per subagent and closes it (see background-panes). Don't open,
   check or close them; outside Herdr there are none, and nothing changes.
3. **While they run:** don't poll and don't read the JSONL transcripts. Wait for the completion notifications.
4. **When every track is done:** summarize each one (branch, commits, loose ends) and point out the leftover worktrees
   (`git worktree list`) for merging or removal.

The pane shows `track-monitor.sh`: state, commits since the base, files being edited, activity and the final result.
One frame by hand: `MONITOR_ONCE=1 bash ~/.claude/skills/multi-agent-panes/track-monitor.sh '<title>' <agentId> [base]`;
`MONITOR_WORKTREE=<path>` for an agent told to work in an existing worktree.
