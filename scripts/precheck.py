#!/usr/bin/env python3
"""Catch on Linux, in seconds, what would otherwise fail a macOS CI round.

Usage (from the repository root):
    precheck.py              every check below (`make precheck`)
    precheck.py --source     only checks 1 and 2 (no git, no make)
    --root DIR               a repository root other than the current one

Sessions run on Linux without a Swift toolchain, so a compile error or a
source rule that a unit test enforces shows up only after ~30 minutes of
macOS runners. A session runs `make precheck` before every push and pushes
only when it exits 0 (CLAUDE.md, "Process: CI trains"). CI runs it too, in
the "Shared docs" job, so the rules cannot drift from the tests unnoticed.

1. Test target membership. project.yml says which source folders and files
   each unit-test target compiles (DreaMailTests leaves out UI/, App/ and a
   few Support/ files). A test file that uses a type or a free function
   declared only in a file the target does not compile fails to build. The
   check is a heuristic, tuned for few false positives: a capitalised
   identifier (not after a dot) or a free-function call in a test file,
   outside comments and strings, whose only declarations are at file scope
   in sources the target does not compile. A name declared anywhere in the
   compiled sources, nested or not, counts as available.

2. Source rules that unit tests check by reading the sources (RULES below).
   Each names the test it mirrors and reads the patterns and the expected
   lists from that test's own source, so the two cannot drift; when the
   test changes shape and they can no longer be read, the rule fails and
   says so, instead of passing silently. Rules not mirrored, because they
   need a lexer or only check fixed lines of one file, are listed in
   NOT_MIRRORED.

3. The existing Linux checks: `make docs-check`,
   .github/scripts/check-workflows.py, and, when origin/main exists,
   .github/scripts/check-shared-docs.py against the merge base with
   origin/main for the current branch.

Exit status 1 when anything fails; every finding is listed with file:line.
Standard library only.
"""

from __future__ import annotations

import argparse
import fnmatch
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

# ---------------------------------------------------------------- Swift text


def strip_swift(text: str, keep_strings: bool = False) -> str:
    """TEXT with comments (and, unless KEEP_STRINGS, string literals) blanked.

    Newlines are kept, so offsets map to the same line numbers. Handles
    `//`, nested `/* */`, "…", multi-line \"\"\"…\"\"\" and raw #"…"#
    literals. Interpolations stay code: `"\\(a == "X" ? b : c)"` keeps `a`, `b`
    and `c` and blanks "X".
    """
    out: list[str] = []
    i, n = 0, len(text)

    def blank(chunk: str) -> str:
        return "".join("\n" if c == "\n" else " " for c in chunk)

    while i < n:
        c = text[i]
        if text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end == -1 else end
            out.append(blank(text[i:end]))
            i = end
        elif text.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(blank(text[i:j]))
            i = j
        elif c == "#" or c == '"':
            hashes = 0
            while i + hashes < n and text[i + hashes] == "#":
                hashes += 1
            if i + hashes >= n or text[i + hashes] != '"':
                out.append(text[i:i + hashes] if hashes else c)
                i = i + hashes if hashes else i + 1
                continue
            j, spans = _string_end(text, i)
            # The literal's text is blanked; its interpolations are code.
            seg = i
            for a, b in spans:
                out.append(text[seg:a] if keep_strings else blank(text[seg:a]))
                out.append(strip_swift(text[a:b], keep_strings))
                seg = b
            out.append(text[seg:j] if keep_strings else blank(text[seg:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _string_end(text: str, i: int) -> tuple[int, list[tuple[int, int]]]:
    """The end of the string literal starting at I (its `#`s or quote), and
    the spans of its top-level `\\( … )` interpolations (inside the parens)."""
    n = len(text)
    hashes = 0
    while text[i + hashes] == "#":
        hashes += 1
    start = i + hashes
    triple = text.startswith('"""', start)
    quote = '"""' if triple else '"'
    closing = quote + "#" * hashes
    escape = "\\" + "#" * hashes
    spans: list[tuple[int, int]] = []
    j = start + len(quote)
    while j < n:
        if text.startswith(escape, j):
            k = j + len(escape)
            if k < n and text[k] == "(":
                close = _paren_end(text, k + 1)
                spans.append((k + 1, close))
                j = close + 1
            else:
                j = k + 1
            continue
        if text.startswith(closing, j):
            return j + len(closing), spans
        if text[j] == "\n" and not triple:
            break
        j += 1
    return j, spans


def _paren_end(text: str, j: int) -> int:
    """The index of the `)` closing an interpolation whose code starts at J;
    strings inside it are skipped whole."""
    depth, n = 1, len(text)
    while j < n:
        c = text[j]
        if c == '"' or (c == "#" and text[j:].lstrip("#").startswith('"')):
            j, _ = _string_end(text, j)
            continue
        if c == "\n":
            return j  # an interpolation never spans lines in a one-line string
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if not depth:
                return j
        j += 1
    return n


STRING_LITERAL = re.compile(r'#"(.*?)"#|"((?:[^"\\\n]|\\.)*)"')


def literals(code: str) -> list[str]:
    """The string literals of CODE (comments already stripped), unescaped
    for the plain form only as far as \\" and \\\\ go."""
    found = []
    for match in STRING_LITERAL.finditer(code):
        if match[1] is not None:
            found.append(match[1])
        else:
            found.append(match[2].replace('\\"', '"').replace("\\\\", "\\"))
    return found


def line_of(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def function_body(text: str, name: str) -> str | None:
    """The body of `func NAME(` in TEXT (comments stripped, strings kept),
    braces included; None when it is not there."""
    code = strip_swift(text, keep_strings=True)
    match = re.search(rf"\bfunc {re.escape(name)}\(", code)
    if not match:
        return None
    start = code.find("{", match.end())
    if start == -1:
        return None
    blanked = strip_swift(code)  # braces inside strings must not count
    depth = 0
    for j in range(start, len(code)):
        if blanked[j] == "{":
            depth += 1
        elif blanked[j] == "}":
            depth -= 1
            if not depth:
                return code[start:j + 1]
    return None


def bracketed(code: str, anchor: str) -> str | None:
    """The text between the `[` that follows ANCHOR in CODE and its `]`."""
    at = code.find(anchor)
    if at == -1:
        return None
    start = code.find("[", at + len(anchor) - 1 if anchor.endswith("[") else at + len(anchor))
    if start == -1:
        return None
    blanked = strip_swift(code)
    depth = 0
    for j in range(start, len(code)):
        if blanked[j] == "[":
            depth += 1
        elif blanked[j] == "]":
            depth -= 1
            if not depth:
                return code[start + 1:j]
    return None


def swift_files(root: Path, relative: str) -> list[Path]:
    base = root / relative
    return sorted(p for p in base.rglob("*.swift") if p.is_file()) if base.is_dir() else []


# -------------------------------------------------------------- project.yml


@dataclass
class Source:
    path: str
    excludes: list[str] = field(default_factory=list)


@dataclass
class Target:
    name: str
    type: str
    sources: list[Source]


class ProjectError(Exception):
    pass


def _code(line: str) -> str:
    return line.split(" #", 1)[0].rstrip() if not line.lstrip().startswith("#") else ""


def parse_targets(text: str) -> list[Target]:
    """The targets of an XcodeGen project.yml, with their type and sources.

    Only the forms the project uses are understood: a `sources:` flow list
    of paths, or a block list of paths and `path:` entries that may carry
    `excludes:`. Anything else under `sources:` raises ProjectError, so a
    new form fails the check instead of being misread.
    """
    lines = [_code(line) for line in text.splitlines()]
    try:
        first = lines.index("targets:") + 1
    except ValueError:
        raise ProjectError("project.yml: no top-level `targets:`") from None
    targets: list[Target] = []
    current: Target | None = None
    i = first
    while i < len(lines):
        line = lines[i]
        if line and not line.startswith(" "):
            break  # the next top-level key
        if m := re.fullmatch(r"  ([A-Za-z0-9_-]+):", line):
            current = Target(m[1], "", [])
            targets.append(current)
        elif current and (m := re.fullmatch(r"    type: (\S+)", line)):
            current.type = m[1]
        elif current and (m := re.fullmatch(r"    sources: \[(.*)\]", line)):
            current.sources = [Source(p.strip()) for p in m[1].split(",") if p.strip()]
        elif current and line == "    sources:":
            i += 1
            while i < len(lines) and (not lines[i] or lines[i].startswith("      ")):
                entry = lines[i]
                if not entry:
                    i += 1
                    continue
                if m := re.fullmatch(r"      - path: (\S+)", entry):
                    current.sources.append(Source(m[1]))
                elif m := re.fullmatch(r"      - (\S+)", entry):
                    current.sources.append(Source(m[1]))
                elif entry == "        excludes:" and current.sources:
                    i += 1
                    while i < len(lines) and (not lines[i] or lines[i].startswith("          ")):
                        if m := re.fullmatch(r"          - (\S+)", lines[i]):
                            current.sources[-1].excludes.append(m[1].strip("\"'"))
                        elif lines[i]:
                            raise ProjectError(f"project.yml:{i + 1}: unexpected `{lines[i].strip()}`")
                        i += 1
                    continue
                else:
                    raise ProjectError(f"project.yml:{i + 1}: precheck does not understand "
                                       f"`{entry.strip()}` under {current.name}'s sources")
                i += 1
            continue
        i += 1
    return targets


def compiled_files(root: Path, target: Target) -> set[Path]:
    files: set[Path] = set()
    for source in target.sources:
        base = root / source.path
        if base.is_file():
            files.add(base)
            continue
        for path in swift_files(root, source.path):
            rel = path.relative_to(base).as_posix()
            if any(fnmatch.fnmatch(rel, pattern) or fnmatch.fnmatch(path.name, pattern)
                   for pattern in source.excludes):
                continue
            files.add(path)
    return files


# --------------------------------------------------------- 1. membership

# A file-scope declaration: no indentation; attributes and access/other
# modifiers allowed, `private`/`fileprivate` excluded (not visible to tests).
TOP_DECL = re.compile(
    r"^(?:@[\w.]+(?:\([^)\n]*\))?\s+)*"
    r"(?:(?:public|internal|package|open|final|indirect|nonisolated|nonisolated\(unsafe\))\s+)*"
    r"(?P<kind>class|struct|enum|protocol|actor|typealias|func)\s+(?P<name>[A-Za-z_]\w*)",
    re.M)
ANY_TYPE_DECL = re.compile(
    r"\b(?:class|struct|enum|protocol|actor|typealias|associatedtype)\s+([A-Za-z_]\w*)")
ANY_VALUE_DECL = re.compile(r"\b(?:func|let|var|case)\s+([A-Za-z_]\w*)")
TYPE_USE = re.compile(r"(?<![.\w])([A-Z]\w*)\b")
CALL_USE = re.compile(r"(?<![.\w])([a-z_]\w*)\s*\(")


def membership_findings(root: Path) -> list[str]:
    project = root / "project.yml"
    targets = parse_targets(project.read_text(encoding="utf-8"))
    every_source = [p for p in (root / "Sources").rglob("*.swift") if p.is_file()]
    findings: list[str] = []
    stripped: dict[Path, str] = {}

    def code(path: Path) -> str:
        if path not in stripped:
            stripped[path] = strip_swift(path.read_text(encoding="utf-8", errors="replace"))
        return stripped[path]

    for target in targets:
        if target.type != "bundle.unit-test":
            continue
        compiled = compiled_files(root, target)
        if not compiled:
            raise ProjectError(f"{target.name}: compiles no Swift file; is the root right?")
        types: set[str] = set()
        values: set[str] = set()
        for path in compiled:
            text = code(path)
            types.update(ANY_TYPE_DECL.findall(text))
            values.update(ANY_VALUE_DECL.findall(text))
        # Declared at file scope only in sources this target leaves out.
        missing_types: dict[str, str] = {}
        missing_funcs: dict[str, str] = {}
        for path in every_source:
            if path in compiled:
                continue
            for m in TOP_DECL.finditer(code(path)):
                rel = path.relative_to(root).as_posix()
                if m["kind"] == "func":
                    if m["name"] not in values:
                        missing_funcs.setdefault(m["name"], rel)
                elif m["name"] not in types:
                    missing_types.setdefault(m["name"], rel)
        tests_dirs = [s.path for s in target.sources if s.path.startswith("Tests/")]
        for test in sorted(p for d in tests_dirs for p in swift_files(root, d)):
            text = code(test)
            rel = test.relative_to(root).as_posix()
            seen: set[str] = set()
            for regex, missing, what in ((TYPE_USE, missing_types, "type"),
                                         (CALL_USE, missing_funcs, "function")):
                for m in regex.finditer(text):
                    name = m[1]
                    if name in missing and name not in seen:
                        seen.add(name)
                        findings.append(
                            f"{rel}:{line_of(text, m.start(1))}: {target.name} does not compile "
                            f"{what} `{name}` (declared in {missing[name]}, outside the target's "
                            "sources in project.yml)")
    return findings


# --------------------------------------------------------- 2. source rules


class RuleError(Exception):
    """A mirrored test changed shape: the rule can no longer be read."""


@dataclass
class Rule:
    name: str
    mirrors: str  # Tests/…/File.swift:testName
    check: object  # callable(root) -> list[str]


def _test(root: Path, mirrors: str) -> str:
    """The body of the test MIRRORS names ("File.swift:testName")."""
    file, func = mirrors.split(":")
    path = root / "Tests/DreaMailTests" / file
    if not path.is_file():
        raise RuleError(f"{mirrors}: test file not found")
    body = function_body(path.read_text(encoding="utf-8"), func)
    if body is None:
        raise RuleError(f"{mirrors}: test function not found")
    return body


def _need(value, mirrors: str, what: str):
    if not value:
        raise RuleError(f"{mirrors}: cannot read {what} from the test any more; "
                        "update scripts/precheck.py with the test")
    return value


def _rel(root: Path, path: Path) -> str:
    return path.relative_to(root).as_posix()


def _first_line(text: str, needle: str) -> int:
    return line_of(text, max(text.find(needle), 0))


PGP_TEST = "PGPInspectionTests.swift:testAppCodeReachesItOnlyThroughTheSwitch"


def rule_pgp_switch(root: Path) -> list[str]:
    """Outside Sources/DreaMail/PGP/, only the listed files may name an
    OpenPGP identifier, doc comments included (the test reads raw text)."""
    body = _test(root, PGP_TEST)
    pattern = _need(re.search(r'NSRegularExpression\(\s*pattern:\s*#"(.*?)"#', body), PGP_TEST,
                    "the pattern")[1]
    expected = set(literals(_need(bracketed(body, "Set(users.keys), ["), PGP_TEST,
                                  "the expected files")))
    _need(expected, PGP_TEST, "the expected files")
    _need("/Sources/DreaMail/PGP/" in body, PGP_TEST, "the PGP/ exclusion")
    regex = re.compile(pattern)
    users: dict[str, tuple[str, int]] = {}
    for path in swift_files(root, "Sources"):
        if "/Sources/DreaMail/PGP/" in "/" + _rel(root, path):
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if m := regex.search(text):
            users[path.name] = (_rel(root, path), line_of(text, m.start()), m[0])
    findings = [f"{rel}:{line}: names `{word}` outside PGP/ and is not in the test's list "
                f"(mirrors {PGP_TEST}; a doc comment counts)"
                for name, (rel, line, word) in sorted(users.items()) if name not in expected]
    findings += [f"Tests/DreaMailTests/PGPInspectionTests.swift: `{name}` is listed but no longer "
                 f"names OpenPGP code: remove it from the list (mirrors {PGP_TEST})"
                 for name in sorted(expected - users.keys())]
    return findings


CHAT_TEST = "ChatSyncTests.swift:testOnlyTheChatFolderReadsTheCache"


def rule_chat_cache(root: Path) -> list[str]:
    body = _test(root, CHAT_TEST)
    names = literals(_need(bracketed(body, "for name in ["), CHAT_TEST, "the names"))
    prefixes = _need(re.findall(r'hasPrefix\("([^"]+)"\)', body), CHAT_TEST, "the folder")
    allowed = set(re.findall(r'relative != "([^"]+)"', body))
    return _names_outside(root, "Sources/DreaMail", names,
                          lambda rel, name: rel.startswith(tuple(prefixes)) or rel in allowed,
                          CHAT_TEST)


CALENDAR_API_TEST = "CalendarFeaturesTests.swift:testNothingOutsideTheCalendarFolderUsesTheCalendarAPI"


def rule_calendar_api(root: Path) -> list[str]:
    body = _test(root, CALENDAR_API_TEST)
    names = literals(_need(bracketed(body, "let names = ["), CALENDAR_API_TEST, "the names"))
    table = _need(bracketed(body, "Set<String>] = ["), CALENDAR_API_TEST, "the allowed files")
    allowed = {m[1]: set(literals(m[2]))
               for m in re.finditer(r'"([^"]+)":\s*\[([^\]]*)\]', table)}
    _need(allowed, CALENDAR_API_TEST, "the allowed files")
    prefixes = _need(re.findall(r'hasPrefix\("([^"]+)"\)', body), CALENDAR_API_TEST, "the folder")
    return _names_outside(root, "Sources/DreaMail", names,
                          lambda rel, name: rel.startswith(tuple(prefixes))
                          or name in allowed.get(rel, ()),
                          CALENDAR_API_TEST)


CALENDAR_PANEL_TEST = "CalendarPanelDataTests.swift:testOnlyThePanelReadsTheEventCache"


def rule_calendar_panel(root: Path) -> list[str]:
    body = _test(root, CALENDAR_PANEL_TEST)
    allowed = set(literals(_need(bracketed(body, "let allowed: Set<String> = ["),
                                 CALENDAR_PANEL_TEST, "the allowed files")))
    names = literals(_need(bracketed(body, "for name in ["), CALENDAR_PANEL_TEST, "the names"))
    return _names_outside(root, "Sources/DreaMail", names,
                          lambda rel, name: f"Sources/DreaMail/{rel}" in allowed,
                          CALENDAR_PANEL_TEST)


def _names_outside(root: Path, folder: str, names: list[str], ok, mirrors: str) -> list[str]:
    """Each Swift file under FOLDER that contains one of NAMES (raw text,
    comments included, as the tests read it) where OK(rel, name) is false."""
    _need(names, mirrors, "the names")
    findings = []
    for path in swift_files(root, folder):
        rel = path.relative_to(root / folder).as_posix()
        text = path.read_text(encoding="utf-8", errors="replace")
        for name in names:
            if name in text and not ok(rel, name):
                findings.append(f"{folder}/{rel}:{_first_line(text, name)}: names `{name}` "
                                f"(mirrors {mirrors})")
    return findings


CALENDAR_SWITCH_TEST = "CalendarFeaturesTests.swift:testNoCallerOutsideCalendarOverridesTheSwitch"


def rule_calendar_switch(root: Path) -> list[str]:
    # The needles are fixed in the test's code, not in a list; the check
    # below fails if the test no longer carries them.
    body = _test(root, CALENDAR_SWITCH_TEST)
    needles = ["enabled:", "CalendarAuthorization.request", ".gated("]
    for needle in needles:
        _need(f'line.contains("{needle}")' in body, CALENDAR_SWITCH_TEST, f"`{needle}`")
    findings = []
    for path in swift_files(root, "Sources/DreaMail"):
        if "/Sources/DreaMail/Calendar/" in "/" + _rel(root, path):
            continue
        lines = path.read_text(encoding="utf-8", errors="replace").split("\n")
        for number, line in enumerate(lines, start=1):
            if "Calendar" in line and any(n in line for n in needles):
                findings.append(f"{_rel(root, path)}:{number}: a line naming Calendar passes "
                                f"the switch or calls the gate (mirrors {CALENDAR_SWITCH_TEST})")
    return findings


MCP_TEST = "MCPServerGateTests.swift:testTheServerIsCreatedAndAdvertisedOnlyInStartMCPServer"


def rule_mcp_server(root: Path) -> list[str]:
    body = _test(root, MCP_TEST)
    needles = ["MCPServer(tools:", 'mcp.json\\")']
    for needle in needles:
        _need(f'text.contains("{needle}")' in body, MCP_TEST, f"`{needle}`")
    gate = (root / "Tests/DreaMailTests/MCPServerGateTests.swift").read_text(encoding="utf-8")
    store = _need(re.search(r'static let mailStorePath = "([^"]+)"', gate), MCP_TEST,
                  "mailStorePath")[1]
    findings = []
    for path in swift_files(root, "Sources/DreaMail"):
        rel = _rel(root, path)
        if rel == store:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for needle in ("MCPServer(tools:", 'mcp.json")'):
            if needle in text:
                findings.append(f"{rel}:{_first_line(text, needle)}: `{needle}` outside "
                                f"{store} (mirrors {MCP_TEST})")
    return findings


KEY_TEST = "PGPInspectionTests.swift:testNoPrivateKeyMaterialInTheRepositorySources"


def rule_private_key(root: Path) -> list[str]:
    body = _test(root, KEY_TEST)
    pieces = _need(re.search(r'let marker = "([^"]+)" \+ "([^"]+)"', body), KEY_TEST, "the marker")
    marker = pieces[1] + pieces[2]
    findings = []
    for folder in ("Sources", "Tests"):
        for path in swift_files(root, folder):
            text = path.read_text(encoding="utf-8", errors="replace")
            if marker in text:
                findings.append(f"{_rel(root, path)}:{_first_line(text, marker)}: private-key "
                                f"block (mirrors {KEY_TEST})")
    return findings


RULES = [
    Rule("OpenPGP reached only through the switch", PGP_TEST, rule_pgp_switch),
    Rule("Chat cache only in Chat/", CHAT_TEST, rule_chat_cache),
    Rule("Calendar API only in Calendar/", CALENDAR_API_TEST, rule_calendar_api),
    Rule("Calendar switch not overridden", CALENDAR_SWITCH_TEST, rule_calendar_switch),
    Rule("Calendar event cache only in the panel", CALENDAR_PANEL_TEST, rule_calendar_panel),
    Rule("MCP server only in startMCPServer", MCP_TEST, rule_mcp_server),
    Rule("No private-key block", KEY_TEST, rule_private_key),
]

# Tests that read the sources but are not mirrored here, and why. They
# still run in CI's unit-test job.
NOT_MIRRORED = {
    "LogHygieneTests.testNoLogCallExposesAnErrorDescriptionOrAnIdentifier":
        "a Swift/ObjC lexer of log calls (LogScan in the test file)",
    "OldProductNameTests / RemovedProductReferenceTests / ForkIdentityTests":
        "name bans with allow-lists built by Swift string interpolation",
    "Tests that assert fixed lines of one file (repoFile(...).contains(...))":
        "they break only when that file is edited; read the test before editing it",
}


def rule_findings(root: Path) -> list[str]:
    findings = []
    for rule in RULES:
        try:
            findings += rule.check(root)
        except RuleError as error:
            findings.append(f"precheck rule \"{rule.name}\": {error}")
    return findings


# ------------------------------------------------------- 3. existing checks


def run(command: list[str], root: Path) -> bool:
    print(f"$ {' '.join(command)}", flush=True)
    return subprocess.run(command, cwd=root).returncode == 0


def git(root: Path, *args: str) -> str | None:
    result = subprocess.run(["git", *args], cwd=root, capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def existing_checks(root: Path) -> list[str]:
    failed = []
    if not run(["make", "--no-print-directory", "docs-check"], root):
        failed.append("make docs-check")
    if not run([sys.executable, ".github/scripts/check-workflows.py"], root):
        failed.append("check-workflows.py")
    if git(root, "rev-parse", "--verify", "--quiet", "origin/main") is None:
        print("origin/main not found: check-shared-docs.py skipped")
        return failed
    branch = git(root, "rev-parse", "--abbrev-ref", "HEAD")
    base = git(root, "merge-base", "origin/main", "HEAD")
    if not branch or branch == "HEAD" or not base:
        print("No branch checked out: check-shared-docs.py skipped")
        return failed
    if not run([sys.executable, ".github/scripts/check-shared-docs.py", base, branch], root):
        failed.append("check-shared-docs.py")
    return failed


# -------------------------------------------------------------------- main


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--source", action="store_true",
                        help="only the membership and source-rule checks")
    args = parser.parse_args(argv)
    root = args.root.resolve()

    errors = 0
    try:
        membership = membership_findings(root)
    except ProjectError as error:
        membership = [str(error)]
    for finding in membership:
        print(f"error: {finding}")
    print(f"Test target membership: {len(membership)} finding(s)")
    errors += len(membership)

    rules = rule_findings(root)
    for finding in rules:
        print(f"error: {finding}")
    print(f"Source rules ({len(RULES)} mirrored tests): {len(rules)} finding(s)")
    errors += len(rules)

    if not args.source:
        failed = existing_checks(root)
        for name in failed:
            print(f"error: {name} failed")
        errors += len(failed)

    print("precheck: OK" if not errors else f"precheck: {errors} error(s); do not push")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
