"""scripts/collect_docs.py: pending fragments fold into the shared documents
in order, the fragments go, and nothing changes when there is nothing to
collect. Sample documents only: the real ones live under docs/, which the
macOS run skips for a docs-only change.

    python3 -m unittest discover -s scripts/tests -v
"""

import importlib.util
import subprocess
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "collect_docs.py"
spec = importlib.util.spec_from_file_location("collect_docs", SCRIPT)
collect_docs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(collect_docs)

PLAN = """\
# Piano

### Aggiunti

- ☐ **C-10** Dieci.
- ☑ **C-30** Trenta.
- ☐ **C-20** Venti, fuori ordine.

## Stato

| Step | Branch | PR | Stato |
|---|---|---|---|
| — | `fix/old` | #5 | Unito |
"""

CHANGELOG = """\
# Changelog

## [Unreleased]

- **Old.** Entry.

## [0.7.0] - 2026-11-13
"""

REGISTER = """\
# Registro

Versione: 0.2
Ultimo aggiornamento: 1 dicembre 2026
Stato: documento in evoluzione

## 2. Decisioni confermate

| ID | Decisione | Motivazione |
|---|---|---|
| DEC-001 | **Uno** | Uno. |
| DEC-003 | **Tre** | Tre. |

## 15. Registro delle modifiche

| Data | Versione | Modifica |
|---|---|---|
| 2026-11-19 | 0.1 | Prima. |
| 2026-12-01 | **0.2** | Seconda. |

---
"""

FULL = """\
# feature/full

## docs/piano-sviluppo.md: Stato

| — | `feature/full` | #12 | Unito: full. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-25** Venticinque.
- ☐ **C-40** Quaranta.

## CHANGELOG.md: Unreleased

- **Full.** First line
  second line.

## docs/registro-decisioni.md: Decisioni

| DEC-002 | **Due** | Due. |

## docs/registro-decisioni.md: Versioni

| 2026-12-04 | **0.3** | Aggiunta DEC-002. |
"""

SMALL = """\
## CHANGELOG.md: Unreleased

- **Small.** Entry.

## docs/piano-sviluppo.md: Stato

| — | `fix/small` | #11 | Unito: small. |
"""


class CollectDocsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "docs" / "pending").mkdir(parents=True)
        self.put("docs/piano-sviluppo.md", PLAN)
        self.put("CHANGELOG.md", CHANGELOG)
        self.put("docs/registro-decisioni.md", REGISTER)
        self.put("docs/pending/README.md", "# Format\n\n## not a section of a fragment\n")

    def put(self, name: str, text: str) -> None:
        (self.root / name).write_bytes(text.encode("utf-8"))

    def get(self, name: str) -> str:
        return (self.root / name).read_bytes().decode("utf-8")

    def snapshot(self) -> dict:
        return {p.relative_to(self.root): p.read_bytes()
                for p in sorted(self.root.rglob("*")) if p.is_file()}

    def run_main(self, *args: str):
        out, err = StringIO(), StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            status = collect_docs.main([*args, "--root", str(self.root)])
        return status, out.getvalue(), err.getvalue()

    def test_nothing_to_collect_leaves_every_byte(self):
        before = self.snapshot()
        for args in ((), ("--check",)):
            status, _, _ = self.run_main(*args)
            self.assertEqual(status, 0)
            self.assertEqual(self.snapshot(), before)

    def test_fragments_fold_in_order_and_go(self):
        self.put("docs/pending/feature-full.md", FULL)
        self.put("docs/pending/fix-small.md", SMALL)
        status, out, err = self.run_main()
        self.assertEqual(status, 0, err)
        self.assertIn("Collected 2 fragment(s)", out)
        self.assertEqual(sorted(p.name for p in (self.root / "docs/pending").iterdir()),
                         ["README.md"])

        # Each check goes after the last one with a lower C-id; plan rows by PR.
        self.assertEqual(self.get("docs/piano-sviluppo.md"), PLAN.replace(
            "- ☐ **C-20** Venti, fuori ordine.\n",
            "- ☐ **C-20** Venti, fuori ordine.\n- ☐ **C-25** Venticinque.\n"
            "- ☐ **C-40** Quaranta.\n") +
            "| — | `fix/small` | #11 | Unito: small. |\n"
            "| — | `feature/full` | #12 | Unito: full. |\n")

        self.assertEqual(self.get("CHANGELOG.md"), CHANGELOG.replace(
            "## [Unreleased]\n\n",
            "## [Unreleased]\n\n- **Full.** First line\n  second line.\n\n"
            "- **Small.** Entry.\n\n"))

        register = self.get("docs/registro-decisioni.md")
        self.assertIn("| DEC-001 | **Uno** | Uno. |\n| DEC-002 | **Due** | Due. |\n"
                      "| DEC-003 |", register)
        self.assertIn("| 2026-12-01 | **0.2** | Seconda. |\n"
                      "| 2026-12-04 | **0.3** | Aggiunta DEC-002. |\n\n---", register)
        self.assertIn("Versione: 0.3\nUltimo aggiornamento: 4 dicembre 2026\n", register)

        # A second run finds nothing and changes nothing: idempotent.
        before = self.snapshot()
        status, out, _ = self.run_main()
        self.assertEqual((status, self.snapshot()), (0, before))
        self.assertIn("Collected 0 fragment(s)", out)

    def test_plan_table_need_not_be_last(self):
        self.put("docs/piano-sviluppo.md", PLAN + "\n## Dopo\n\nTesto.\n")
        self.put("docs/pending/fix-small.md", SMALL)
        self.assertEqual(self.run_main()[0], 0)
        self.assertIn("| #5 | Unito |\n| — | `fix/small` | #11 | Unito: small. |\n\n## Dopo",
                      self.get("docs/piano-sviluppo.md"))

    def test_lower_version_keeps_the_header(self):
        self.put("docs/registro-decisioni.md", REGISTER.replace(
            "| 2026-11-19 | 0.1 |", "| 2026-11-18 | 0.0.9 | Zero. |\n| 2026-11-19 | 0.1 |"))
        self.put("docs/pending/fix-late.md",
                 "## docs/registro-decisioni.md: Versioni\n\n| 2026-12-05 | 0.1.5 | Tarda. |\n")
        self.assertEqual(self.run_main()[0], 0)
        register = self.get("docs/registro-decisioni.md")
        self.assertIn("| 0.1 | Prima. |\n| 2026-12-05 | 0.1.5 | Tarda. |\n| 2026-12-01 |", register)
        self.assertIn("Versione: 0.2\nUltimo aggiornamento: 1 dicembre 2026\n", register)

    def assert_refused(self, *messages: str):
        before = self.snapshot()
        for args in ((), ("--check",)):
            status, _, err = self.run_main(*args)
            self.assertEqual(status, 1, args)
            for message in messages:
                self.assertIn(message, err)
            self.assertEqual(self.snapshot(), before, "a refused run wrote something")

    def test_duplicate_ids_are_refused(self):
        cases = {
            "C-id in the plan": ("- ☐ **C-020** Doppio.", "docs/piano-sviluppo.md: Prove",
                                 "C-020 is already used in docs/piano-sviluppo.md"),
            "DEC in the register": ("| DEC-003 | **X** | X. |",
                                    "docs/registro-decisioni.md: Decisioni",
                                    "DEC-003 is already used in docs/registro-decisioni.md"),
            "version in the register": ("| 2026-12-04 | 0.2.0 | X. |",
                                        "docs/registro-decisioni.md: Versioni",
                                        "version 0.2.0 is already used"),
        }
        for name, (line, heading, message) in cases.items():
            with self.subTest(name):
                self.put("docs/pending/fix-dup.md", f"## {heading}\n\n{line}\n")
                self.assert_refused(message)
        self.put("docs/pending/fix-dup.md", "## docs/piano-sviluppo.md: Prove\n\n- ☐ **C-40** A.\n")
        self.put("docs/pending/fix-dup2.md", "## docs/piano-sviluppo.md: Prove\n\n- ☐ **C-40** B.\n")
        self.assert_refused("docs/pending/fix-dup2.md: C-40 is already used in "
                            "docs/pending/fix-dup.md")

    def test_malformed_fragments_are_refused(self):
        cases = {
            "unknown section": ("## Changelog\n\n- x\n", "unknown section 'Changelog'"),
            "text outside": ("intro\n\n## CHANGELOG.md: Unreleased\n\n- x\n",
                             "text outside a section"),
            "empty section": ("## CHANGELOG.md: Unreleased\n\n", "is empty"),
            "no section": ("# title only\n", "no section"),
            "twice": ("## CHANGELOG.md: Unreleased\n\n- a\n\n## CHANGELOG.md: Unreleased\n\n- b\n",
                      "appears twice"),
            "bad check": ("## docs/piano-sviluppo.md: Prove\n\n- C-50 senza grassetto\n",
                          "malformed checks line"),
            "bad plan row": ("## docs/piano-sviluppo.md: Stato\n\n| a | b |\n",
                             "malformed plan line"),
            "bad changelog": ("## CHANGELOG.md: Unreleased\n\nNot a bullet\n",
                              "starts with '- '"),
        }
        for name, (text, message) in cases.items():
            with self.subTest(name):
                self.put("docs/pending/fix-bad.md", text)
                self.assert_refused(message)
        (self.root / "docs/pending/fix-bad.md").unlink()
        self.put("docs/pending/Bad Name.md", SMALL)
        self.assert_refused("a fragment is a file named")

    def test_symbolic_links_are_refused(self):
        outside = self.root / "outside.md"
        outside.write_text(SMALL)
        link = self.root / "docs/pending/fix-link.md"
        link.symlink_to(outside)
        self.assert_refused("docs/pending/fix-link.md: a fragment is a file named")
        link.unlink()
        self.put("docs/pending/fix-small.md", SMALL)
        changelog = self.root / "CHANGELOG.md"
        outside.write_text(CHANGELOG)
        changelog.unlink()
        changelog.symlink_to(outside)
        self.assert_refused("CHANGELOG.md: missing, or not a regular file")

    def test_control_characters_in_a_name_are_not_echoed(self):
        self.put("docs/pending/x\n::warning::y.md", SMALL)
        status, _, err = self.run_main("--check")
        self.assertEqual(status, 1)
        self.assertNotIn("\n::warning", err)

    def test_missing_anchor_is_refused(self):
        self.put("CHANGELOG.md", CHANGELOG.replace("## [Unreleased]", "## Unreleased"))
        self.put("docs/pending/fix-small.md", SMALL)
        self.assert_refused("no '## [Unreleased]' heading")

    def test_pr_number_from_the_merge_commit(self):
        def git(*args):
            subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                            "-c", "commit.gpgsign=false", *args],
                           cwd=self.root, check=True, capture_output=True)
        git("init", "-q")
        git("add", "-A")
        git("commit", "-q", "-m", "base")
        self.put("docs/pending/fix-a.md",
                 "## docs/piano-sviluppo.md: Stato\n\n| — | `fix/a` | — | Unito: a. |\n")
        git("add", "-A")
        git("commit", "-q", "-m", "Fix a (#9)")
        self.put("docs/pending/fix-b.md",
                 "## docs/piano-sviluppo.md: Stato\n\n| — | `fix/b` | — | Unito: b. |\n")
        git("add", "-A")
        git("commit", "-q", "-m", "Fix b, not squash-merged")
        # The name used again: the latest merge gives the number.
        git("rm", "-q", "docs/pending/fix-a.md")
        git("commit", "-q", "-m", "Collect (#10)")
        self.put("docs/pending/fix-a.md",
                 "## docs/piano-sviluppo.md: Stato\n\n| — | `fix/a` | — | Unito: a. |\n")
        git("add", "-A")
        git("commit", "-q", "-m", "Fix a again (#13)")
        self.put("docs/pending/.DS_Store", "\0binary")
        self.put("docs/pending/fix-c.md",
                 "## docs/piano-sviluppo.md: Stato\n\n| — | `fix/c` | #7 | Unito: c. |\n")
        self.assertEqual(self.run_main()[0], 0)
        self.assertTrue(self.get("docs/piano-sviluppo.md").endswith(
            "| #5 | Unito |\n| — | `fix/c` | #7 | Unito: c. |\n"
            "| — | `fix/a` | #13 | Unito: a. |\n| — | `fix/b` | — | Unito: b. |\n"))
        self.assertTrue((self.root / "docs/pending/.DS_Store").exists())


if __name__ == "__main__":
    unittest.main()
