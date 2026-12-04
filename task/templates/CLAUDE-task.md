# Task {{LABEL}} (epic: {{EPIC_LABEL}})

This folder holds one task: one subfolder per repository (git worktree on the task branch). TASK.md is the
task's memory; the epic's EPIC.md (shared decisions) is added by the SessionStart hook in .claude/settings.json.
Both come back after a compaction.

@TASK.md

- Work inside the right repository's subfolder; the task root is only for notes.
- Keep TASK.md current: Context, Decisions and Next step; Log entries only with `task log "<text>"` (the newest
  stay in TASK.md, older ones move to LOG.md, which no session loads).
- The task cycle: `task stage .` shows the stage; when yours is done, `task ready . <next> --note "…"` (the user
  confirms). The change map: `task map . order|set <node> doing|done|failed`. Never edit `.task/` by hand.
- **Language:** talk to the user in the language they write in (usually Brazilian Portuguese): answers, questions,
  plans, reports, and TASK.md Plan, Acceptance, Context and Decisions. English only for what herdr shows (panels, hub,
  labels, TASK.md Next step, map labels and summaries, `task ready --note`), commands, code and comments, commit
  messages and branch names.
