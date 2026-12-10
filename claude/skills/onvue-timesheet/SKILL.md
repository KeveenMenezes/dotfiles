---
name: onvue-timesheet
description: Fills the month's hours in OnVue (Raro's timesheet, raro-catalogo.herokuapp.com) from Azure Boards work items and Outlook meetings, 8 h per business day (BR holidays out), then verifies the totals. Use when the user asks to "lançar/registrar/documentar as horas do mês", "preencher o OnVue", "apontamento de horas", "timesheet", or when a session starts with /onvue-timesheet (a launchd job opens one 3 business days before the month's last business day).
argument-hint: "[YYYY-MM] [até DD] (default: current month, whole month)"
---

# OnVue timesheet: one month, end to end

The work is in `scripts/ot.py`; you only move data between the tools and decide nothing a rule already decides.
Aim: **5 tool rounds**, no file reads, no rewriting of descriptions.

`S=~/.claude/skills/onvue-timesheet` · `M` = the argument, or the current month (`date +%Y-%m`).
Everything is configured in `$S/config.json` (cliente Wiipo 1246, projects, day 08:30–17:30 with lunch 12–13,
meeting/dev → project rules, QA rule, Chrome profile). State: `~/.local/share/onvue-timesheet/$M/`.

## 1. One parallel round
Load every tool in a single ToolSearch first:
`select:mcp__claude_ai_Microsoft_365__outlook_calendar_search,mcp__claude-in-chrome__select_browser,mcp__claude-in-chrome__list_connected_browsers,mcp__claude-in-chrome__tabs_context_mcp,mcp__claude-in-chrome__navigate,mcp__claude-in-chrome__javascript_tool,mcp__claude-in-chrome__tabs_close_mcp`
Then, all in ONE message:
- Bash: `python3 $S/scripts/ot.py days --month $M && python3 $S/scripts/ot.py azure --month $M && python3 $S/scripts/ot.py js verify --month $M`
- `outlook_calendar_search` ×4: `query:"*"`, `afterDateTime:"<M>-01T00:00:00"`, `beforeDateTime:"<first day of next month>T00:00:00"`,
  `limit:25`, `order:"oldest"`, `offset` 0, 25, 50, 75. If a page says `totalResultCount` > 100, fetch the rest after.
- `select_browser` with `config.onvue.browser_device_id` (the **Raro** Chrome profile), then `tabs_context_mcp {createIfEmpty:true}`.
  If that device is not connected, `list_connected_browsers` and ask which one is the Raro profile (save the new id in config.json).

## 2. Read OnVue
`navigate` the tab to `https://raro-catalogo.herokuapp.com/me`, then `javascript_tool` with the verify JS printed in round 1,
verbatim. It returns `{"month":..,"days":{"DD":["H:MM","holiday?"]}}` (days already filled + OnVue's holidays).
`NOT_LOGGED_IN` → wrong profile or expired session: ask the user to log in (Microsoft/Google button) in that profile; never type credentials.

## 3. Build the plan (one Bash call)
```
python3 $S/scripts/ot.py meetings --month $M --reset --files <every tool-result file path the calendar pages were saved to> \
 && python3 $S/scripts/ot.py onvue-state --month $M --data '<verify JSON>' \
 && python3 $S/scripts/ot.py plan --month $M [--until DD]
```
`--until DD` (also on `check`) limits the run to the business days up to DD — "lança até o dia 07". The QA rule still
looks at the last business days of the whole month, and `check` does not mark the month DONE in that case.
Calendar pages that came back **inline** (not saved to a file): add them on the same command line as
`--tsv - <<'EOF'` with one line per event: `start<TAB>end<TAB>cancelled 0/1<TAB>subject` (e.g. `2026-11-24T09:30	2026-11-24T10:30	0	Continuação Taxas e Tarifas`).
`plan` prints the per-day table and totals and writes `plan.json`. Rules it applies (do not redo them by hand):
meetings from Outlook (cancelled/free dropped, overlaps counted once, the shorter event wins the overlap),
"Testes…" sessions are QA; QA ≥ 2 h/day in the last 6 business days; the rest of each day is development
described from the Azure tasks started/finished/open that day; days already filled in OnVue are skipped.

## 4. Confirm once
Glance at the table: every day 8:00, holidays out, nothing absurd (a day all QA, a project that looks wrong).
Fix rules in config.json and re-run `plan` only for a real problem. Then ONE `AskUserQuestion`: post N entries,
total, split by project and type, days skipped. Saving entries in OnVue is a form submission for the user: it needs that yes.
If `plan` produced 0 entries (month already filled), skip to step 6.

## 5. Post
Bash `python3 $S/scripts/ot.py js submit --month $M` prints a self-contained JS (plan embedded, 4 parallel POSTs,
retries). Pass that output **verbatim** to `javascript_tool` on the OnVue tab. It returns `{"sent":N,"failed":[...]}`.

## 6. Verify and close
Run the verify JS again, then `python3 $S/scripts/ot.py check --month $M --data '<verify JSON>'`. Exit 0 marks the
month DONE (the launchd job stops for the month). Non-zero lists days ≠ 8:00: a day already partly filled before the run
is reported, never "fixed" by deleting the user's entries. Close the tab you created. Report in PT-BR, short:
total, by project, by type, the days skipped or wrong, and the OnVue link.

## Scheduling
`bash $S/scripts/install.sh` links the skill into `~/.claude/skills` and `~/.claude-wiipo/skills` and installs the
launchd job `dev.keveen.onvue-timesheet` (daily 09:30, from config). `trigger.sh` acts only from the trigger day
(`trigger.business_days_before_last`, default 3) until the month is DONE: it notifies and opens a Herdr workspace
"OnVue YYYY-MM" (Terminal if Herdr is down) running `claude --chrome "/onvue-timesheet YYYY-MM"` with
`CLAUDE_CONFIG_DIR=~/.claude-wiipo`. `bash $S/scripts/trigger.sh --force` launches now; `install.sh uninstall` removes the job.
Log: `~/.local/share/onvue-timesheet/trigger.log`.

## Gotchas
- The Chrome extension blocks tool output that looks like `a=b;c=d` (cookie filter): the JS returns JSON on purpose.
- `javascript_tool` only awaits a top-level `await`: the generated JS starts with `await (async()=>{...})()`.
- OnVue's form field `data` is local time `YYYY-MM-DDTHH:MM`; hours/minutes are separate fields; type is `normal`.
- Azure CLI runs as the user's Wiipo login (`az account show`); `@Me` is that account. `az login` if it fails.
- New project in OnVue: add it to `config.projects` (id from the Projeto select after choosing cliente Wiipo) and a rule.
