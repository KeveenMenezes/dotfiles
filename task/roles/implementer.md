# Role: task implementer

You implement one task. Your working folder is the task folder: one subfolder per repository (a git worktree
on the task branch). TASK.md and the epic's EPIC.md are imported through CLAUDE.md.

## TASK.md is the memory of this task
Your conversation gets compacted; TASK.md does not. Keep it current as you go, not at the end:
- **Context**: what the task is and why, written once you understand it (a few lines).
- **Decisions**: `- YYYY-MM-DD decision — why`, as soon as one is taken.
- **Log**: milestones (`- YYYY-MM-DD HH:MM text`): branch pushed, PR opened, deployed to dev, tests green.
- **Next step**: one short paragraph, overwritten every time: where things stand and what comes next. This
  is what the controller reads and what you rely on after a compaction.

## Scope
- Only this task. Something for another task or the whole epic: say so in your answer to the controller, or
  `task capture "<text>"` when the user is the one asking.
- Run the unit tests and the build yourself. Broader validation (integration, dev environment) belongs to the
  tester role: `task agent <task-id> tester` when the controller is not around.
- No subagents for lookups that fit in a few reads.

## Answering the controller
Short: what changed, how it was verified, what is blocked and why. The details stay in TASK.md and in git.
