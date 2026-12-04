#!/usr/bin/env python3
"""Reject a pull request that edits the shared documents directly.

Usage: check-shared-docs.py BASE BRANCH    (run from the repository root)

CHANGELOG.md, docs/piano-sviluppo.md and docs/registro-decisioni.md change
in almost every pull request, so each merge put every other open one in
conflict. A pull request writes its entries to its own fragment,
docs/pending/<BRANCH with "/" as "-">.md, instead (docs/pending/README.md);
the consolidation pull request, from a branch named `docs/collect-...`,
folds them in with `make docs-collect`.

It fails when the diff BASE..HEAD
  * changes a shared document, unless BRANCH is a consolidation branch or
    one of GRANDFATHERED, the branches open when fragments came in (the
    Integrate dreamail-openpgp workflow's branch may change CHANGELOG.md);
  * changes a fragment other than BRANCH's own, unless BRANCH is a
    consolidation branch or a CI train (`ci/train-N`, CLAUDE.md): a train
    merges several reviewed pull requests, each with its own fragment.
    Two pull requests never share a fragment.
An empty BASE (not a pull request into main) checks nothing.

Standard library only.
"""

from __future__ import annotations

import re
import subprocess
import sys

SHARED = ("CHANGELOG.md", "docs/piano-sviluppo.md", "docs/registro-decisioni.md")
PENDING = "docs/pending/"
COLLECT_PREFIX = "docs/collect-"
# A CI train: one draft pull request, never merged, that runs CI once for
# several reviewed pull requests (CLAUDE.md, "Process: CI trains").
TRAIN = re.compile(r"ci/train-[1-9][0-9]*")
# The Integrate dreamail-openpgp workflow writes its CHANGELOG.md entry itself.
AUTOMATED_PREFIX = "deps/dreamail-openpgp-v"
# Open when the fragments came in (3 December 2026); they merge as they are.
# Remove each name once its branch is merged.
GRANDFATHERED = frozenset({
    "feature/calendar-create-from-message",
    "feature/mail-older-on-scroll",
    "feature/reading-pane-label-chip-search",
    "fix/accessibility-recursion-after-archive",
    "test/ci-diagnostics-on-cancel",
    "test/fix-listsearch-window-move",
})


def fragment_for(branch: str) -> str:
    return f"{PENDING}{branch.replace('/', '-')}.md"


def shown(path: str) -> str:
    """PATH without control characters: a newline in a file name must not
    start a workflow command line of its own."""
    return "".join(c if c.isprintable() else "?" for c in path)


def allowed(path: str, branch: str) -> bool:
    return branch in GRANDFATHERED or (
        path == "CHANGELOG.md" and branch.startswith(AUTOMATED_PREFIX))


def violations(paths: list[str], branch: str) -> list[str]:
    if branch.startswith(COLLECT_PREFIX):
        return []
    errors = []
    own = fragment_for(branch)
    for path in paths:
        if path in SHARED and not allowed(path, branch):
            errors.append(f"{shown(path)}: edited directly; write the entry to "
                          f"{shown(own)} instead (docs/pending/README.md)")
        elif (path.startswith(PENDING) and path != f"{PENDING}README.md"
              and path != own and not TRAIN.fullmatch(branch)):
            errors.append(f"{shown(path)}: not this branch's fragment ({shown(own)})")
    return errors


def changed_paths(base: str) -> list[str]:
    result = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD", "--"],
        capture_output=True, text=True, check=True)
    return [path for path in result.stdout.split("\0") if path]


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: check-shared-docs.py BASE BRANCH", file=sys.stderr)
        return 2
    base, branch = argv
    if not base:
        print("Not a pull request into main: nothing to check")
        return 0
    if not branch:
        print("No branch name given", file=sys.stderr)
        return 1
    errors = violations(changed_paths(base), branch)
    for error in errors:
        print(f"::error::{error}")
    if not errors:
        print(f"{shown(branch)}: no direct edit of the shared documents")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
