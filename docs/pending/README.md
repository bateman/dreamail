# Pending documentation fragments

A pull request does not edit `CHANGELOG.md`, `docs/piano-sviluppo.md` or
`docs/registro-decisioni.md`. Every merge into `main` would put each other
open pull request in conflict, and a merge from `main` costs a full macOS CI
run. CI rejects such an edit (the "Shared docs" job,
`.github/scripts/check-shared-docs.py`).

Instead, each pull request writes its entries to one new file of its own:

    docs/pending/<branch name, "/" replaced by "-">.md

For branch `fix/mark-read-open-thread` that is
`docs/pending/fix-mark-read-open-thread.md`. A pull request touches only its
own fragment, so two pull requests never conflict on one.

## Format

An optional `# title` on the first line, then one or more of these sections,
each at most once, with the heading written exactly as here. Each section
holds the lines as they will appear in the target document, in the language
of that document (the plan and the register in Italian, the changelog in
English).

```markdown
# fix/mark-read-open-thread

## docs/piano-sviluppo.md: Stato

| — | `fix/mark-read-open-thread` | — | Unito (livello standard): … |

## docs/piano-sviluppo.md: Prove

- ☐ **C-134** Segna come letto come Gmail (branch `fix/mark-read-open-thread`, DEC-123), …

## CHANGELOG.md: Unreleased

- **Mark as read as in Gmail.** Settings → Appearance → "Mark a
  conversation as read" offers Gmail's choices: …

## docs/registro-decisioni.md: Decisioni

| DEC-123 | **Segna come letto: ritardo e conversazione aperta, come Gmail** | … |

## docs/registro-decisioni.md: Versioni

| 2026-12-03 | **0.65** | Aggiunta DEC-123: … |
```

- **Stato**: rows of the plan's "Stato" table, written as they should read
  once merged. Leave the PR column `—` if the number is not known yet: the
  collection fills it in from the squash-merge commit ("Title (#N)").
- **Prove**: manual checks, one line each, `- ☐ **C-nnn** …`.
- **Unreleased**: one or more changelog bullets; continuation lines are
  indented.
- **Decisioni**: `| DEC-nnn | … | … |` rows.
- **Versioni**: `| YYYY-MM-DD | **x.yy** | … |` rows. The register's
  "Versione:" and "Ultimo aggiornamento:" lines follow the highest version
  when the fragments are collected; do not edit them.

C-ids, DEC numbers and register versions must be unique across all pending
fragments and the shared documents: `make docs-check` (and CI) fails on a
duplicate. Take the next free number after both the shared documents and
the other fragments on `main`, and the numbers the orchestrator gave the
other open pull requests. If two open pull requests pick the same one, the
check fails for the second on its next run: renumber in its fragment. If
both are already merged, the check fails on `main` and on every pull
request: renumber on a `docs/collect-...` branch (the only one that may edit
any fragment), run `make docs-collect` there and merge it first.

## Collecting

The orchestrator folds the fragments in with a consolidation pull request
from a branch named `docs/collect-<date>`, the only branch allowed to edit
the shared documents:

```sh
git switch -c docs/collect-2026-12-04 origin/main
make docs-collect      # fold every fragment in, then delete it
git add -A && git commit -m "Collect the pending doc fragments"
```

`make docs-collect` places plan rows at the end of the "Stato" table by PR
number, checks in the last C-nn list by C-id, decisions by DEC number,
version rows by version, and changelog entries at the top of
"Unreleased", the highest PR first (entries without a known PR number
above them). It refuses, writing nothing, on a
malformed fragment or a duplicate id; with no fragment it changes nothing.
The pull request changes only `docs/` and `CHANGELOG.md`, so CI skips the
macOS jobs for it.

A revert of a merged pull request removes its fragment, or its entries if
they were already collected: both are edits another branch may not make, so
do that part on a `docs/collect-...` branch.
