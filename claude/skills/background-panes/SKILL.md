---
name: background-panes
description: Use whenever you run something in the background (Bash with run_in_background, deploys, long builds, Monitor) while inside Herdr. Opens live follow-up panes, at most 4; beyond that it consolidates everything into a single dashboard.
---

# Follow-up panes for background tasks

The user watches what runs in the background live; the controller spends no tokens on it. Every layout, queue and
recycling decision lives in `bg-pool.sh` (deterministic), and the monitors are plain bash.

## When to use
- Any Bash with `run_in_background`, a command expected to take more than ~30s (deploy, build, tests, synth) or Monitor.
- NOT for subagents: those use the multi-agent-panes skill. Both share the same 4-pane limit.
- NOT for apps the user asked to run and try by hand (servers, front ends that keep running): those go to run-panes;
  finite builds, tests and deploys stay here.
- Do not use it for quick commands or outside Herdr (`test "${HERDR_ENV:-}" = 1`; if it fails, carry on without panes and without saying so).
- Requires `jq`. If no Herdr skill is in context, `herdr --skill` is not needed: `bg-pool.sh` makes every
  call.

## How to use
Variables below: `S=~/.claude/skills/background-panes`, `D=<session scratchpad>/bg-panes`.

1. **Launch the command** ending with `; echo "__EXIT__ $?"` (end marker). In pipelines, start with
   `set -o pipefail;` so the code reflects the real failure. Keep the output file the Bash tool returns
   ("Output is being written to: …"). For Monitor or another command without its own file, send the output to
   `$D/<slug>.log` with `2>&1 | tee -a $D/<slug>.log` and use that file.
2. **Register it and give it a pane:** `bash $S/bg-pool.sh add $D '<short label>' <file>` — a single call, right after
   the launch (several tasks can go in one Bash, one line each). It prints where the task ended up:
   - `pane <id>` — its own pane (reused or new). Created with `--no-focus`, stacked in the right column by
     splitting the tallest pane, which keeps the heights even.
   - `dashboard <id>` — the pool of 4 is full (counting the multi-agent-panes panes): the first time, the pool's last
     pane becomes the **consolidated dashboard**, with one row per task (colored state, label, elapsed time, `▣` in a
     pane / `·` only on the dashboard, last output line). New tasks join it.
   - `no pane: …` — all 4 panes belong to the other skill; the task is only registered. Carry on without saying so.
   - **Inside a task** (the working folder is under a task folder with TASK.md and the task is open in herdr),
     `bg-pool.sh` asks `baton bg` for the task's **bg tab** and puts the panes there instead of next to you: the
     agents' tab stays clean and the user opens the bg tab to watch. The pool of 4 is then that tab (shared by
     the task's roles). `BG_IN_TAB=1` keeps the old behaviour. Nothing changes in how you call it.
3. **Recycling is automatic:** a finished task holds its pane with ✓ for 60s (✗ for 5min, to leave time to read the
   error). After that, the pane's own monitor takes over the oldest active task that is only on the dashboard and
   renames itself; with no queue, the pane is free for the next `add`. Do nothing and do no polling for this.
4. **While they run:** wait for the completion notifications. To check without reading output: `bash $S/bg-pool.sh status $D`
   (one line per task + pool occupancy). For the content, an occasional `tail` on the file — never read the whole
   output through the monitor or the panes; they are for the user.
5. **Wrap-up:** when `status` shows `active: 0` and there is nothing else to launch, `bash $S/bg-pool.sh close $D`
   (ctrl+c on the monitors, and it closes only this skill's panes), unless the user asks to keep them.

## What the monitor shows (`bg-monitor.sh`, only reads the output, redraws every 1s)
- **Task:** title bar colored by state — yellow with a spinner (running), green ✓ (`__EXIT__ 0`), red ✗
  with the code (`__EXIT__ ≠0`), grey ◌ (no new output for 90s+). Below it: elapsed time, how long ago the last
  line came out, file size, and the last output lines filling the pane height (`tail`, never the whole file).
  ANSI stripped, `\r` progress bars reduced to their last state, lines with error/failed/exception/fatal in
  red and warn in yellow (summaries such as `0 Error(s)` and `Failed: 0` don't count), cut with … at the current width.
- **Dashboard:** active tasks first (oldest at the top), then finished ones (most recent at the top); header with
  `N running · N ✓ · N ✗`, yellow while something runs.
- The `[exited with code N]` marker that Claude Code writes into its own background files also ends the
  task, but `__EXIT__` takes priority (the harness code is that of the final `echo`, always 0).

## Quick tweaks
- Standalone use, without the pool: `bash $S/bg-monitor.sh '<label>' <file>` or `bash $S/bg-monitor.sh --dashboard $D`.
- Test one frame without a pane: `MONITOR_ONCE=1 COLUMNS=80 LINES=20 bash $S/bg-monitor.sh '<label>' <file>`.
- Limits at the top of `bg-lib.sh`: `max_panes` (4), `stale_after` (90s), `done_hold` (60s), `fail_hold` (300s).
- State in `$D`: `bg-tasks.tsv` (id, label, file, start, pane or `-`) and `panes.tsv` (pane, `task`|`dashboard`),
  written under a `mkdir` lock. The panes follow these files on their own: changing a pane's role or task does not
  require restarting the monitor.
- `herdr pane run` types the command into the pane's shell (nushell here), so the pool only passes `bash <script> <args>`
  with single-quoted arguments — no inline bash syntax.
- The pool is counted from the real layout (`herdr pane layout`): every pane in the tab besides the user's takes a slot.
  `bash $S/bg-pool.sh count` shows how many are taken.
