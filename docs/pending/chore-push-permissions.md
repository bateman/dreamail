# chore/push-permissions

## CHANGELOG.md: Unreleased

- **Claude Code sessions push work branches without a prompt.** A
  `PreToolUse` hook (`scripts/claude-allow-branch-push.py`) approves exactly
  `git push [-u] origin <feature|fix|test|chore|docs|refactor>/<name>` and
  `git push [-u] origin ci/train-<n>`, with nothing after the branch name.
  Every other push still goes through the normal permission check. Deny rules
  in `.claude/settings.json` also block pushes to `main`, refspecs with a
  colon or `+`, `--force`, `--delete` and `--mirror`.
