---
name: run-panes
description: Use when the user asks you to run an app for them to try by hand ("roda o app", "sobe o back e o front", "roda local pra eu ver", "run it manually", "start the server") while inside Herdr. Each app runs in its own pane of a "run" tab — a real terminal the user scrolls, stops and restarts — and keeps running after you finish. Not for builds, tests or deploys (background-panes).
---

# Apps the user runs by hand, one pane each

The user tests by hand; you only bring the apps up, confirm they are ready and hand over. Every app runs **inside**
its own herdr pane (not Bash `run_in_background`), so the user sees what it prints, scrolls, presses ctrl+c and
restarts it, and it outlives you. `run-pool.sh` makes every herdr call; do not split or type into panes yourself.

## When to use
- The user asks to run / start / bring up an app, server, front end, worker or emulator to look at or try.
- NOT for finite commands (build, tests, migrations, deploys, synth): those go to background-panes.
- Outside Herdr (`test "${HERDR_ENV:-}" = 1` fails, or `run-pool.sh` exits 3): run the app with Bash as usual, without
  saying anything about panes.

## How to use
`S=~/.claude/skills/run-panes`

1. **Start each app**, one call per app, with its own folder and its command (bash syntax is fine: it runs through
   `bash -lc`, whatever the pane shell is):
   `bash $S/run-pool.sh up '<label>' <cwd> '<command>'` → `pane <id> tab <id>`.
   Labels are short app names (`api`, `web`, `worker`), no ` · ` and no quotes. The tab is `run` in your workspace —
   inside a task folder whose task is open, the task's workspace (`baton run-tab`) — created the first time and
   reused after. `up` with a label that already has a pane stops it (ctrl+c) and starts the new command **in the
   same pane**; new labels split the tab evenly: 2 columns, then a 2×2 grid, at most 6 apps (`RUN_MAX`).
2. **Wait until each one is ready**: `bash $S/run-pool.sh wait '<label>' '<regex>' [seconds]` (default 90 s) with the
   app's ready line, e.g. `listening|Listening on`, `Local:`, `Now listening on`, `ready in`, `Started .* in`. It uses
   `herdr pane wait-output`, marks the pane `<label> · ready` and, on a timeout or an early exit, prints only the
   last 25 lines. Diagnose from those; if you need more, `read '<label>' 80` — never the whole scrollback.
3. **Hand over**: `bash $S/run-pool.sh focus` shows the run tab to the user. In chat: each app with its URL/port,
   how to stop (ctrl+c in the pane, or ask you: "para os apps"), and that they keep running. Then stop there.
4. **Do not drive the test** (no clicking through the app, no test requests, no polling) unless the user asks. When
   they report a problem, read that app's tail: `bash $S/run-pool.sh read '<label>' [lines]` (default 40).
5. **Restart / stop on request**: `restart '<label>'` (ctrl+c, same command, same pane); `stop '<label>'` or
   `stop --all` (ctrl+c each pane and close it; `--all` closes the tab). Apps and the tab stay until the user asks.

## Reading the state
- `bash $S/run-pool.sh status` → one line per app: `running`, `ready`, `exited <code>`, `stopped`, and its pane.
- Pane labels show the same thing on the pane border: `api`, `api · ready`, `api · exited 1`. When an app ends, its
  pane prints `[run-panes] api exited (1) · ↑ enter runs it again` and the user can rerun it from the pane shell.

## Notes
- Commands are kept in `${XDG_STATE_HOME:-~/.local/state}/run-panes/<tab>/<label>.sh` (for `restart`); the pane only
  gets `bash run-app.sh <that file>`, so quoting never reaches the pane shell (nushell here).
- Ports already in use, missing `.env`, a database tunnel that is down: say what the tail shows and what is needed;
  do not change the user's environment to make it start unless they ask.
