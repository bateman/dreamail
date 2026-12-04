#!/usr/bin/env python3
"""PreToolUse hook (Bash): approve, without a prompt, exactly one form of push.

    git push [-u] origin <prefix>/<name>

<prefix> is a work-branch prefix (feature, fix, test, chore, docs, refactor)
or ci/train-. Nothing may follow the branch name: no refspec colon, no "+",
no flags, no second argument, no quoting. Any other command gets no answer
from this hook, so the normal permission check (and prompt) still applies.
main is never a work branch, so it can never be pushed this way.
"""
import json
import re
import sys

ALLOWED = re.compile(
    r"git push (?:-u )?origin (?!.*\.\.)"
    r"(?:(?:feature|fix|test|chore|docs|refactor)/[A-Za-z0-9_-][A-Za-z0-9._-]*(?:/[A-Za-z0-9_-][A-Za-z0-9._-]*)*"
    r"|ci/train-[A-Za-z0-9._-]+)"
)


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command")
    if not isinstance(command, str) or not ALLOWED.fullmatch(command):
        return 0
    json.dump({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "allow",
            "permissionDecisionReason": "Work-branch push to origin (CLAUDE.md)",
        }
    }, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
