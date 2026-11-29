# Task {{LABEL}} (epic: {{EPIC_LABEL}})

This folder holds one task: one subfolder per repository (git worktree on the task branch). TASK.md is the
task's memory; the epic's EPIC.md (shared decisions) is added by the SessionStart hook in .claude/settings.json.
Both come back after a compaction.

@TASK.md

- Work inside the right repository's subfolder; the task root is only for notes.
- Keep TASK.md current: Context, Decisions, Next step and Log (`- YYYY-MM-DD HH:MM text`).
