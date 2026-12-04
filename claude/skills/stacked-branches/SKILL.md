---
name: stacked-branches
description: Use before rebasing or force-pushing a branch that was built on top of another pull request once that base PR is merged (squash merges in particular) — "rebase onto develop/main after the base PR merged", "the parent PR was squashed", stacked or dependent branches. The checks that must pass before history is rewritten, and the exact rebase and push.
---

# Stacked branches: rebasing after the base PR is merged

Applies only to a branch built on top of another PR, after that base PR is merged. Before rewriting history:

1. `git fetch`, and confirm the base PR is merged and which commit it became.
2. Confirm the old base tip is an ancestor of the child branch, and that the merge commit carries the same content
   (`git diff <old-base-tip> <merge-commit>` empty, or only differences you can explain).
3. Preserve local work (`--autostash` or a commit) and make sure the remote child branch has no commits you don't
   have.

Then `git rebase --onto <target> <old-base-tip> <branch>`, check that the diff against the target holds only this
branch's changes, and push with `--force-with-lease=<branch>:<pre-rebase-sha>` (never a bare `--force`; only on
the user's own branch). If any check fails, stop and report instead of forcing.
