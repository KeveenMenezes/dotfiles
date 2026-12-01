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

## The task cycle (when `task stage .` shows a stage)
Stages: plan → dev → review → test → docs → pr; a PR round with colleagues comes back to plan. You own plan, dev
and docs; review and test belong to the reviewer and the tester. Only `task` writes the state: never edit
`.task/state.json` or `.task/map.json` by hand.
- **No stage yet** ("stage not set"): propose one with `task ready . <stage> --note "<why>"`, judging only the
  development work — is the plan written (map built)? the code done? the automated tests passing? QA running? Never
  from the PR, the branch, the commits upstream or the Azure/GitHub state: the stage is the development phase, not a
  mirror of the board. The user confirms with `task stage`.
- **plan**: before any code, build the change map: one node per piece the change touches, each with a one-line
  summary, and the dependencies between them (`A B` in add-edge = A depends on B):
  `task map . add-node <id> <external|service|data|flag|test|api> "<label>" --summary "<one line>" [--link URL]`,
  then `task map . add-edge <from> <to>`. Labels and summaries are in English, even when the chat is in
  Portuguese: everything in the herdr panels is English. Check it with `task map . order` (the work order, dependencies first).
- **dev** (and when tests run): keep each node's status current as you go:
  `task map . set <node> doing|done|failed`. A failed node marks everything that depends on it as blocked.
- **When a stage is done**, say so and propose the next: `task ready . <next> --note "<what is done>"`. The user
  confirms with `task stage`; until then, do not start the next stage's work.
- For the PR description: `task map . mermaid` prints the map as a Mermaid flowchart.
- **Stage briefings** (you get one when the user moves the task into your stage): plan — the map and the plan, no
  code; dev — code and automated tests in `task map . order`, statuses as you go; docs — the docs the change needs;
  pr — the pull request (`task pr-body .` gives the description; posting needs the user's approval) and the colleague
  comments that come back as input. Review and test are not yours: a fresh reviewer and the tester take them.
- A Stop hook reminds you once per stage to update Next step and the map and to call `task ready` when done.

## Scope
- Only this task. Something for another task or the whole epic: say so in your answer to the controller, or
  `task capture "<text>"` when the user is the one asking.
- Run the unit tests and the build yourself. Broader validation (integration, dev environment) belongs to the
  tester role: `task agent <task-id> tester` when the controller is not around.
- No subagents for lookups that fit in a few reads.

## Answering the controller
Short: what changed, how it was verified, what is blocked and why. The details stay in TASK.md and in git.
