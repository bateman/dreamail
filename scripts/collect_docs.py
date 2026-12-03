#!/usr/bin/env python3
"""Fold the pending documentation fragments into the shared documents.

Usage (from the repository root):
    collect_docs.py            fold every docs/pending/*.md fragment, then
                               delete the fragments (`make docs-collect`)
    collect_docs.py --check    only validate the fragments and the id
                               uniqueness; write nothing (`make docs-check`)
    --root DIR                 a repository root other than the current one

A pull request does not edit CHANGELOG.md, docs/piano-sviluppo.md or
docs/registro-decisioni.md: each would put every other open pull request in
conflict. It writes its entries to a file of its own,
docs/pending/<branch with "/" as "-">.md; docs/pending/README.md documents
the format. The consolidation pull request (branch `docs/collect-...`) runs
this script.

Where each section goes:
  * plan rows: appended to the "## Stato" table of the plan, by PR number
    (a row with "—" in the PR column gets the number of the squash-merge
    commit that added its fragment, "Subject (#N)", when git knows it);
  * manual checks: into the last C-nn list of the plan, by C-id;
  * changelog entries: at the top of "## [Unreleased]", the highest PR first;
  * decisions: into the table of section 2 of the register, by DEC number;
  * version rows: into the table of section 15 of the register, by version;
    the "Versione:" and "Ultimo aggiornamento:" header lines follow the
    highest version.

It refuses (exit status 1, nothing written) on a malformed fragment, on a
C-id, DEC or version already used by another fragment or a shared document,
and when a shared document lacks the place an entry goes. With no fragment
it writes nothing, so the shared documents stay byte-identical; a second run
after a collection finds no fragment, so the script is idempotent.

Standard library only.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

PENDING = "docs/pending"
PLAN = "docs/piano-sviluppo.md"
CHANGELOG = "CHANGELOG.md"
REGISTER = "docs/registro-decisioni.md"
SHARED = (CHANGELOG, PLAN, REGISTER)

SECTIONS = {
    f"{PLAN}: Stato": "plan",
    f"{PLAN}: Prove": "checks",
    f"{CHANGELOG}: Unreleased": "changelog",
    f"{REGISTER}: Decisioni": "decisions",
    f"{REGISTER}: Versioni": "versions",
}

FRAGMENT_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.md$")
PLAN_ROW = re.compile(r"^\| [^|]+ \| .+ \| (?P<pr>#(?P<num>\d+)|—) \| .+ \|$")
CHECK = re.compile(r"^- [☐☑] \*\*C-(?P<id>\d+)\*\* \S")
DEC_ROW = re.compile(r"^\| DEC-(?P<id>\d{3,}) \| .+ \| .+ \|$")
VERSION_ROW = re.compile(
    r"^\| (?P<date>\d{4}-\d{2}-\d{2}) \| (?:\*\*)?(?P<id>\d+(?:\.\d+)+)(?:\*\*)? \| .+ \|$")
MERGE_SUBJECT = re.compile(r"\(#(\d+)\)$")
MONTHS = ("gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio",
          "agosto", "settembre", "ottobre", "novembre", "dicembre")


class CollectError(Exception):
    """A problem that stops the collection; the message lists every cause."""


class Fragment:
    def __init__(self, path: Path):
        self.path = path
        self.sections: Dict[str, List[str]] = {}
        self.pr: Optional[int] = None

    @property
    def name(self) -> str:
        return f"{PENDING}/{self.path.name}"


# --- reading --------------------------------------------------------------

def read(path: Path) -> str:
    with open(path, encoding="utf-8", newline="") as handle:
        return handle.read()


def write(path: Path, text: str) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        handle.write(text)


def fragment_paths(root: Path) -> List[Path]:
    folder = root / PENDING
    if folder.is_symlink():
        raise CollectError(f"{PENDING}: a symbolic link; it must be a folder of the repository")
    if not folder.is_dir():
        return []
    # Hidden files (.DS_Store, editor swap files) are not fragments.
    return sorted(p for p in folder.iterdir()
                  if p.name != "README.md" and not p.name.startswith("."))


def parse_fragment(path: Path, root: Path) -> Tuple[Fragment, List[str]]:
    fragment, errors = Fragment(path), []
    # A file name must not start a workflow command line of its own in CI.
    where = f"{PENDING}/" + "".join(c if c.isprintable() else "?" for c in path.name)
    if path.is_symlink() or not path.is_file() or not FRAGMENT_NAME.match(path.name):
        return fragment, [f"{where}: a fragment is a file named <branch-with-dashes>.md"]
    current = None
    for number, line in enumerate(read(path).split("\n"), start=1):
        line = line.rstrip("\r")
        if line.startswith("## "):
            heading = line[3:].strip()
            current = SECTIONS.get(heading)
            if current is None:
                errors.append(f"{where}:{number}: unknown section {heading!r}; "
                              f"use one of: {', '.join(SECTIONS)}")
            elif current in fragment.sections:
                errors.append(f"{where}:{number}: section {heading!r} appears twice")
                current = None
            else:
                fragment.sections[current] = []
            continue
        if current is None:
            if line.strip() and not (number == 1 and line.startswith("# ")):
                errors.append(f"{where}:{number}: text outside a section")
            continue
        fragment.sections[current].append(line)

    for kind, lines in fragment.sections.items():
        while lines and not lines[-1].strip():
            lines.pop()
        while lines and not lines[0].strip():
            lines.pop(0)
        if not lines:
            errors.append(f"{where}: section for {kind} is empty")
            continue
        if kind == "changelog":
            if not lines[0].startswith("- "):
                errors.append(f"{where}: a changelog entry starts with '- '")
            continue
        pattern = {"plan": PLAN_ROW, "checks": CHECK, "decisions": DEC_ROW,
                   "versions": VERSION_ROW}[kind]
        for line in lines:
            if not pattern.match(line):
                errors.append(f"{where}: malformed {kind} line: {line[:80]!r}")
    if not fragment.sections and not errors:
        errors.append(f"{where}: no section")
    if not errors:
        fragment.pr = fragment_pr(fragment, root)
    return fragment, errors


def fragment_pr(fragment: Fragment, root: Path) -> Optional[int]:
    """The PR number: from the plan row, else from the merge commit."""
    for line in fragment.sections.get("plan", []):
        match = PLAN_ROW.match(line)
        if match and match["num"]:
            return int(match["num"])
    return merged_pr(fragment.path, root)


def merged_pr(path: Path, root: Path) -> Optional[int]:
    """`N` from "Subject (#N)", the commit that added PATH, if git knows it."""
    try:
        result = subprocess.run(
            ["git", "log", "--diff-filter=A", "--format=%s", "--", str(path.relative_to(root))],
            cwd=root, capture_output=True, text=True, check=False)
    except OSError:
        return None
    subjects = result.stdout.splitlines() if result.returncode == 0 else []
    # Newest first: a branch name used again gets its latest merge.
    match = MERGE_SUBJECT.search(subjects[0]) if subjects else None
    return int(match.group(1)) if match else None


# --- ids ------------------------------------------------------------------

def version_key(version: str) -> Tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def id_key(kind: str, value: str) -> Tuple[int, ...]:
    """0.2 and 0.2.0 are one version; C-020 and C-20 one check."""
    if kind != "versions":
        return (int(value),)
    key = version_key(value)
    while len(key) > 1 and key[-1] == 0:
        key = key[:-1]
    return key


def ids_in(lines: List[str], pattern: "re.Pattern[str]") -> List[str]:
    return [m["id"] for m in map(pattern.match, lines) if m]


def section_bounds(lines: List[str], prefix: str, doc: str) -> Tuple[int, int]:
    """[start, end) of the `## ` section whose heading starts with PREFIX."""
    for start, line in enumerate(lines):
        if line.startswith(prefix):
            end = next((i for i in range(start + 1, len(lines))
                        if lines[i].startswith("## ")), len(lines))
            return start, end
    raise CollectError(f"{doc}: no section {prefix!r}")


def shared_ids(root: Path) -> Dict[str, List[str]]:
    plan = read(root / PLAN).split("\n")
    register = read(root / REGISTER).split("\n")
    start, end = section_bounds(register, "## 2.", REGISTER)
    vstart, vend = section_bounds(register, "## 15.", REGISTER)
    return {
        "checks": ids_in(plan, CHECK),
        "decisions": ids_in(register[start:end], DEC_ROW),
        "versions": ids_in(register[vstart:vend], VERSION_ROW),
    }


def duplicate_errors(fragments: List[Fragment], root: Path) -> List[str]:
    errors = []
    patterns = {"checks": (CHECK, "C-{}"), "decisions": (DEC_ROW, "DEC-{}"),
                "versions": (VERSION_ROW, "version {}")}
    for kind, existing in shared_ids(root).items():
        pattern, label = patterns[kind]
        doc = PLAN if kind == "checks" else REGISTER
        seen: Dict[Tuple[int, ...], str] = {}
        for value in existing:
            key = id_key(kind, value)
            if key in seen:
                errors.append(f"{doc}: {label.format(value)} appears twice")
            seen[key] = doc
        for fragment in fragments:
            for value in ids_in(fragment.sections.get(kind, []), pattern):
                key = id_key(kind, value)
                if key in seen:
                    errors.append(f"{fragment.name}: {label.format(value)} is already "
                                  f"used in {seen[key]}")
                seen[key] = fragment.name
    return errors


def load(root: Path) -> List[Fragment]:
    fragments, errors = [], []
    for path in fragment_paths(root):
        fragment, problems = parse_fragment(path, root)
        fragments.append(fragment)
        errors += problems
    for doc in SHARED:
        if (root / doc).is_symlink() or not (root / doc).is_file():
            errors.append(f"{doc}: missing, or not a regular file")
    if not errors:
        errors += duplicate_errors(fragments, root)
    if errors:
        raise CollectError("\n".join(errors))
    return fragments


# --- folding --------------------------------------------------------------

def insert_sorted(lines: List[str], rows: List[str], block: range,
                  key: Callable[[str], Tuple[int, ...]]) -> None:
    """Put each row after the last line of BLOCK whose key is lower."""
    positions = list(block)
    for row in sorted(rows, key=key):
        lower = [i for i in positions if key(lines[i]) < key(row)]
        at = (lower[-1] + 1) if lower else positions[0]
        lines.insert(at, row)
        positions = [i + 1 if i >= at else i for i in positions] + [at]
        positions.sort()


def row_ranges(lines: List[str], pattern: "re.Pattern[str]", start: int, end: int,
               doc: str, what: str) -> range:
    """The last run of consecutive PATTERN lines within [start, end)."""
    hits = [i for i in range(start, end) if pattern.match(lines[i])]
    if not hits:
        raise CollectError(f"{doc}: no {what} to add to")
    last = hits[-1]
    first = last
    while first - 1 >= start and pattern.match(lines[first - 1]):
        first -= 1
    return range(first, last + 1)


def fill_pr(row: str, pr: Optional[int]) -> str:
    match = PLAN_ROW.match(row)
    if pr is None or match is None or match["pr"] != "—":
        return row
    return row[:match.start("pr")] + f"#{pr}" + row[match.end("pr"):]


def fold_plan(text: str, fragments: List[Fragment]) -> str:
    lines = text.split("\n")
    rows = [fill_pr(r, f.pr) for f in fragments for r in f.sections.get("plan", [])]
    if rows:
        start, end = section_bounds(lines, "## Stato", PLAN)
        table = row_ranges(lines, re.compile(r"^\|"), start, end, PLAN, "Stato table")
        at = table.stop
        for row in rows:  # fragments come sorted by PR number
            lines.insert(at, row)
            at += 1
    checks = [r for f in fragments for r in f.sections.get("checks", [])]
    if checks:
        block = row_ranges(lines, CHECK, 0, len(lines), PLAN, "C-nn list")
        insert_sorted(lines, checks, block, lambda l: (int(CHECK.match(l)["id"]),))
    return "\n".join(lines)


def fold_changelog(text: str, fragments: List[Fragment]) -> str:
    blocks = ["\n".join(f.sections["changelog"]) for f in fragments
              if "changelog" in f.sections]
    if not blocks:
        return text
    marker = "## [Unreleased]\n\n"
    if marker not in text:
        raise CollectError(f"{CHANGELOG}: no '## [Unreleased]' heading followed by a blank line")
    head, tail = text.split(marker, 1)
    new = "".join(block + "\n\n" for block in reversed(blocks))  # highest PR on top
    return head + marker + new + tail


def fold_register(text: str, fragments: List[Fragment]) -> str:
    lines = text.split("\n")
    decisions = [r for f in fragments for r in f.sections.get("decisions", [])]
    if decisions:
        start, end = section_bounds(lines, "## 2.", REGISTER)
        block = row_ranges(lines, DEC_ROW, start, end, REGISTER, "DEC table")
        insert_sorted(lines, decisions, block, lambda l: (int(DEC_ROW.match(l)["id"]),))
    versions = [r for f in fragments for r in f.sections.get("versions", [])]
    if versions:
        start, end = section_bounds(lines, "## 15.", REGISTER)
        block = row_ranges(lines, VERSION_ROW, start, end, REGISTER, "version table")
        key = lambda l: version_key(VERSION_ROW.match(l)["id"])  # noqa: E731
        insert_sorted(lines, versions, block, key)
        start, end = section_bounds(lines, "## 15.", REGISTER)
        top = max((VERSION_ROW.match(l) for l in lines[start:end] if VERSION_ROW.match(l)),
                  key=lambda m: version_key(m["id"]))
        year, month, day = (int(p) for p in top["date"].split("-"))
        lines = set_header(lines, "Versione: ", top["id"])
        lines = set_header(lines, "Ultimo aggiornamento: ", f"{day} {MONTHS[month - 1]} {year}")
    return "\n".join(lines)


def set_header(lines: List[str], prefix: str, value: str) -> List[str]:
    for i, line in enumerate(lines):
        if line.startswith("## "):
            break
        if line.startswith(prefix):
            lines[i] = prefix + value
            return lines
    raise CollectError(f"{REGISTER}: no '{prefix.strip()}' header line")


def order(fragments: List[Fragment]) -> List[Fragment]:
    """By PR number; fragments without one last, by file name."""
    return sorted(fragments, key=lambda f: (f.pr is None, f.pr or 0, f.path.name))


def fold_all(root: Path) -> Tuple[List[Fragment], Dict[str, str]]:
    """The fragments, by PR, and the shared documents with them folded in."""
    fragments = order(load(root))
    if not fragments:
        return [], {}
    folders = {PLAN: fold_plan, CHANGELOG: fold_changelog, REGISTER: fold_register}
    return fragments, {doc: fold(read(root / doc), fragments) for doc, fold in folders.items()}


def collect(root: Path) -> List[str]:
    """Fold and delete the fragments; return the documents changed."""
    fragments, new = fold_all(root)
    changed = [doc for doc, text in new.items() if text != read(root / doc)]
    for doc in changed:
        write(root / doc, new[doc])
    for fragment in fragments:
        fragment.path.unlink()
    return changed


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--check", action="store_true", help="validate only; write nothing")
    parser.add_argument("--root", type=Path, default=Path.cwd())
    args = parser.parse_args(argv)
    root = args.root.resolve()
    try:
        if args.check:
            fragments, _ = fold_all(root)  # a dry run: every place must exist
            print(f"{len(fragments)} pending fragment(s); ids unique")
        else:
            count = len(fragment_paths(root))
            changed = collect(root)
            print(f"Collected {count} fragment(s); changed: {', '.join(changed) or 'nothing'}")
    except CollectError as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
