"""scripts/precheck.py: the Linux pre-push check finds a test that uses a
type its target does not compile and a source rule a unit test enforces,
reads its rules from the tests themselves, and fails loudly when it can no
longer read them.

    python3 -m unittest discover -s scripts/tests -v
"""

import importlib.util
import shutil
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent.parent
SCRIPT = REPO / "scripts" / "precheck.py"
spec = importlib.util.spec_from_file_location("precheck", SCRIPT)
precheck = importlib.util.module_from_spec(spec)
sys.modules["precheck"] = precheck  # dataclasses look the module up
spec.loader.exec_module(precheck)

PROJECT = """\
name: Sample
targets:
  App:
    type: application
    sources: [Sources/App]
  AppTests:
    type: bundle.unit-test
    sources:
      - Tests/AppTests
      # A comment line.
      - path: Sources/App/Core
      - path: Sources/App/Support
        excludes:
          - Styles.swift
  AppUITests:
    type: bundle.ui-testing
    sources: [Tests/AppUITests]
schemes:
  App: {}
"""


class Tree(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel: str, text: str) -> Path:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(textwrap.dedent(text))
        return path


class StripTests(unittest.TestCase):
    def test_comments_and_strings_are_blanked_lines_kept(self):
        text = ('let a = "MailStore" // MailStore\n'
                '/* outer /* MailStore */ still */ let b = #"Mail"Store"#\n'
                'let c = """\nMailStore\n"""\nlet d = MailStore()\n')
        code = precheck.strip_swift(text)
        self.assertEqual(code.count("\n"), text.count("\n"))
        self.assertEqual(code.count("MailStore"), 1)
        self.assertIn("let d = MailStore()", code)

    def test_strings_can_be_kept(self):
        code = precheck.strip_swift('let a = ["x", #"y\\b"#] // "z"\n', keep_strings=True)
        self.assertEqual(precheck.literals(code), ["x", "y\\b"])

    def test_interpolations_are_code_and_their_strings_are_not(self):
        # A real pattern (SidebarToggleUITests): the inner "Show Sidebar" is
        # a string, not the type `Sidebar`.
        code = precheck.strip_swift('let t = "\\(label == "Show Sidebar" ? Foo.a : "b") x" + Bar\n')
        self.assertNotIn("Sidebar", code)
        for name in ("label", "Foo.a", "Bar"):
            self.assertIn(name, code)
        self.assertNotIn("x", code.replace("Bar", ""))

    def test_escaped_quote_does_not_end_the_string(self):
        self.assertNotIn("Leak", precheck.strip_swift('let a = "say \\"Leak\\" now"\n'))


class ProjectTests(Tree):
    def test_targets_sources_and_excludes(self):
        targets = {t.name: t for t in precheck.parse_targets(PROJECT)}
        self.assertEqual(targets["AppTests"].type, "bundle.unit-test")
        self.assertEqual([s.path for s in targets["AppTests"].sources],
                         ["Tests/AppTests", "Sources/App/Core", "Sources/App/Support"])
        self.assertEqual(targets["AppTests"].sources[2].excludes, ["Styles.swift"])
        self.assertEqual([s.path for s in targets["AppUITests"].sources], ["Tests/AppUITests"])

    def test_an_unknown_form_fails_instead_of_being_misread(self):
        text = PROJECT.replace("        excludes:", "        includes:")
        with self.assertRaises(precheck.ProjectError):
            precheck.parse_targets(text)

    def test_the_repository_project_parses(self):
        targets = {t.name: t for t in precheck.parse_targets((REPO / "project.yml").read_text())}
        sources = {s.path: s.excludes for s in targets["DreaMailTests"].sources}
        self.assertIn("Tests/DreaMailTests", sources)
        self.assertIn("MCPServer.swift", sources["Sources/DreaMail/MCP"])
        self.assertNotIn("Sources/DreaMail/UI", sources)


class MembershipTests(Tree):
    def setUp(self):
        super().setUp()
        self.write("project.yml", PROJECT)
        self.write("Sources/App/Core/Model.swift", """\
            struct Model {}
            enum Kind { case a }
            func helper() {}
            """)
        self.write("Sources/App/Support/Styles.swift", """\
            @MainActor final class Palette {}
            private struct Hidden {}
            func paint() {}
            """)
        self.write("Sources/App/UI/MailStore.swift", """\
            final class MailStore {
                struct Model {}
            }
            func helper() {}
            func render() {}
            """)

    def findings(self, test: str) -> list[str]:
        self.write("Tests/AppTests/SampleTests.swift", test)
        return precheck.membership_findings(self.root)

    def test_a_type_only_in_an_uncompiled_folder_is_reported_with_its_line(self):
        found = self.findings("""\
            import XCTest
            final class SampleTests: XCTestCase {
                func testA() {
                    let store: MailStore? = nil
                    _ = store
                }
            }
            """)
        self.assertEqual(len(found), 1, found)
        self.assertIn("Tests/AppTests/SampleTests.swift:4:", found[0])
        self.assertIn("`MailStore`", found[0])
        self.assertIn("Sources/App/UI/MailStore.swift", found[0])

    def test_an_excluded_file_counts_as_uncompiled(self):
        found = self.findings("let p = Palette()\npaint()\n")
        self.assertEqual(len(found), 2, found)
        self.assertTrue(any("`Palette`" in f for f in found))
        self.assertTrue(any("function `paint`" in f for f in found))

    def test_compiled_names_comments_strings_and_members_are_not_reported(self):
        found = self.findings("""\
            // MailStore is app-only; Palette too.
            let s = "MailStore Palette"
            let m = Model(); let k = Kind.a
            helper()
            let x = thing.MailStore
            let r = object.render()
            """)
        self.assertEqual(found, [])

    def test_a_private_type_is_not_a_candidate(self):
        self.assertEqual(self.findings("let h = Hidden()\n"), [])

    def test_a_target_that_compiles_nothing_fails(self):
        self.write("project.yml", PROJECT.replace("Tests/AppTests", "Tests/Missing")
                   .replace("Sources/App/Core", "Sources/Nope").replace("Sources/App/Support", "Sources/Nah"))
        with self.assertRaises(precheck.ProjectError):
            precheck.membership_findings(self.root)


class RuleTests(Tree):
    """The rules run against copies of the real tests, so they read the
    patterns and lists the Swift tests actually use."""

    def setUp(self):
        super().setUp()
        tests = REPO / "Tests" / "DreaMailTests"
        for name in ("PGPInspectionTests.swift", "ChatSyncTests.swift", "CalendarFeaturesTests.swift",
                     "CalendarPanelDataTests.swift", "MCPServerGateTests.swift"):
            target = self.root / "Tests" / "DreaMailTests" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(tests / name, target)
        self.write("Sources/DreaMail/UI/Fine.swift", "struct Fine {}\n")

    def test_the_repository_passes_every_rule(self):
        self.assertEqual(precheck.rule_findings(REPO), [])

    def test_an_openpgp_doc_comment_in_a_new_file_is_reported(self):
        self.write("Sources/DreaMail/UI/NewView.swift", "/// Shows the OpenPGP state.\nstruct NewView {}\n")
        found = precheck.rule_pgp_switch(self.root)
        self.assertIn("Sources/DreaMail/UI/NewView.swift:1: names `OpenPGP`", "\n".join(found))
        self.assertIn("PGPInspectionTests.swift:testAppCodeReachesItOnlyThroughTheSwitch", found[0])

    def test_a_file_in_pgp_is_exempt(self):
        self.write("Sources/DreaMail/PGP/Engine.swift", "struct OpenPGPEngineX {}\n")
        self.assertFalse(any("PGP/Engine.swift" in f for f in precheck.rule_pgp_switch(self.root)))

    def test_chat_and_calendar_names_outside_their_folders(self):
        self.write("Sources/DreaMail/UI/Leak.swift", """\
            let a = ChatStore.self
            let b = CalendarClient.self
            let c = CalendarPanelEventRecord.self
            let d = MCPServer(tools: [])
            """)
        self.write("Sources/DreaMail/Chat/Inside.swift", "let a = ChatStore.self\n")
        found = precheck.rule_findings(self.root)
        joined = "\n".join(found)
        for expected in ("Leak.swift:1: names `ChatStore`", "Leak.swift:2: names `CalendarClient`",
                         "Leak.swift:3: names `CalendarPanelEventRecord`",
                         "Leak.swift:4: `MCPServer(tools:`"):
            self.assertIn(expected, joined)
        self.assertNotIn("Inside.swift", joined)

    def test_a_test_that_changed_shape_fails_the_rule(self):
        path = self.root / "Tests" / "DreaMailTests" / "PGPInspectionTests.swift"
        path.write_text(path.read_text().replace("Set(users.keys)", "Set(users.keys.sorted())"))
        found = precheck.rule_findings(self.root)
        self.assertTrue(any("cannot read the expected files" in f for f in found), found)

    def test_main_exits_nonzero_on_a_finding(self):
        shutil.copy(REPO / "project.yml", self.root / "project.yml")
        self.write("Sources/DreaMail/UI/NewView.swift", "/// OpenPGP\nstruct NewView {}\n")
        out = StringIO()
        with redirect_stdout(out):
            status = precheck.main(["--root", str(self.root), "--source"])
        self.assertEqual(status, 1)
        self.assertIn("do not push", out.getvalue())


if __name__ == "__main__":
    unittest.main()
