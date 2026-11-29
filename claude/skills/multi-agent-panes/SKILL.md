---
name: multi-agent-panes
description: Use when the user asks to run work with multi-agents, parallel tracks or "controller + subagents" — e.g. "run this in 3 tracks", "split it across subagents", "multi-agent on these tasks". Opens one Herdr pane per subagent with a live monitor (state, commits, files being edited, latest actions and the agent's text messages), without spending tokens.
---

# Multi-agent with follow-up panes

Each subagent runs in an isolated worktree; next to the user's pane, one pane per track shows in real time what
the agent is doing. The monitor is plain bash and read-only — the AI cost is only the setup, done once.

## Precondition

- `test "${HERDR_ENV:-}" = 1`. If it fails, say in one line that you are not in Herdr and carry on with the subagents without panes.
- If no Herdr skill is in context, run `herdr --skill` once per session.
- `jq` installed (the monitor depends on it).

## Steps

1. **Commit base:** before launching, save `base=$(git rev-parse HEAD)` — it is where the worktrees start from.
2. **Launch the tracks:** one Agent tool call per track, all in the same message, with `isolation: "worktree"`
   and a short `description` (it becomes the title). The subagents already run in the background; keep each one's `agentId`.
3. **Layout:** check with `herdr pane layout --pane "$HERDR_PANE_ID"`. Split the user's pane to the right and stack
   the N monitor panes with equal height:
   ```bash
   p=$(herdr pane split --pane "$HERDR_PANE_ID" --direction right --ratio 0.5 --no-focus --cwd "$PWD" | jq -r '.result.pane.pane_id')
   # for each following track i = 2..N, split the LAST pane created downwards:
   p=$(herdr pane split --pane "$p" --direction down --ratio <1/(N-i+2)> --no-focus --cwd "$PWD" | jq -r '.result.pane.pane_id')
   ```
   `--ratio` is the fraction kept by the pane being split: N=2 → 0.5; N=3 → 0.33, 0.5; N=4 → 0.25, 0.33, 0.5.
   Always `--no-focus` — never take focus away from the user's pane. With more than 4 tracks, prefer a new tab over
   unreadable panes.
   **Limit shared with background-panes:** the total number of panes next to the user's is 4.
   `bash ~/.claude/skills/background-panes/bg-pool.sh count` says how many already exist. If there are any, do not split
   the user's pane again: stack by splitting downwards (`--ratio 0.5`) the tallest pane of the right column
   (`herdr pane layout`), and open only the tracks that fit the free slots; the rest go to a new tab.
4. **Monitor in each pane:**
   ```bash
   herdr pane rename <id> "Track X · module (tasks)"
   herdr pane run <id> "bash ~/.claude/skills/multi-agent-panes/track-monitor.sh 'Track X · module (tasks)' <agentId> <base>"
   ```
   The script lives in the skill, never in the repo. It finds the transcript by itself (`~/.claude/projects/*/*/subagents/agent-<id>.jsonl`)
   and reads the worktree and branch from the `.meta.json` next to it; if the transcript does not exist yet, it shows "waiting" and tries again.
   What it shows (redraws every 1s; git and the transcript are re-read every 3s — the 4th argument changes that):
   - **title bar colored by state**, readable at a glance across stacked panes: yellow with a spinner
     (working), green `✓` (finished — including via `SubagentHandback`), red `■` (interrupted), grey `◌`
     (stalled for 90s+); on the right, the agent's model
   - elapsed time, last activity, branch and base; counters for tools, edits, commits and context (`ctx 87k`)
   - progress bar `▰▰▰▱▱ 3/5` + current task, if the agent uses TodoWrite
   - commits since the base (hash highlighted) and files being edited with colored status and `+add −del` per file,
     excluding `serverless.template`, via `git --no-optional-locks` so it doesn't fight the agent over `index.lock`
   - once finished, the **Result** section with the agent's hand-off/last message
   - **Activity** with timestamps: tools colored by type (edit yellow, Bash cyan, read blue,
     subagent magenta) and the agent's text messages (`»`, in italics) — the closest thing to its reasoning that can be
     shown; the most recent action is bold with `▶`. It takes all the height left in the pane
   - shortened paths (without the worktree/repo prefix; the scratchpad becomes `scratch/`) and lines cut with `…` at the
     pane width, which is re-read every frame (resizing works)
5. **Confirm** each pane renders with `herdr pane read <id> --source visible --lines 20`. The controller never
   reads the JSONL transcript directly, so it doesn't blow up its own context.
6. **While they run:** don't poll. Wait for the subagents' completion notifications; the panes are for the user.
7. **When every track is done:** ask whether the user wants to keep the panes. If not, for each one:
   `herdr pane send-keys <id> ctrl+c` and `herdr pane close <id>`. Then summarize each track's result (branch,
   commits, loose ends) and point out the leftover worktrees (`git worktree list`) for merging or removal.

## Quick tweaks

- Test one frame without a pane: `MONITOR_ONCE=1 bash ~/.claude/skills/multi-agent-panes/track-monitor.sh 'title' <agentId> <base>`.
- The limits are at the top of the script: `max_commits` (5), `max_files` (8), `max_result` (8 lines), `min_activity` (5).
- `herdr pane run` types the command into the pane's shell (it may not be bash), so pass only `bash <script> <args>` — no
  inline bash syntax.
