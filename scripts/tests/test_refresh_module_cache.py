"""scripts/refresh-module-cache.sh: the stale explicit module cache goes only
when the DreaMailRPGP pin in project.yml changed since the last build.

    python3 -m unittest discover -s scripts/tests -v
"""

import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "refresh-module-cache.sh"
YML = """packages:
  GRDB:
    revision: aaa
  DreaMailRPGP:
    url: https://example.invalid/dreamail-openpgp
    revision: %s
targets:
  DreaMail:
    type: application
"""


class RefreshModuleCacheTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.yml = root / "project.yml"
        self.dd = root / "dd.noindex"
        self.pcm = self.dd / "Build/Intermediates.noindex/SwiftExplicitPrecompiledModules"
        self.other = self.dd / "Build/Products/Debug/keep"
        self.mc = self.dd / "ModuleCache.noindex"

    def pin(self, rev):
        self.yml.write_text(YML % rev)

    def run_script(self):
        return subprocess.run([str(SCRIPT), str(self.dd), str(self.yml)],
                              capture_output=True, text=True)

    def populate(self):
        for d in (self.pcm, self.mc, self.other.parent):
            d.mkdir(parents=True, exist_ok=True)
        self.other.write_text("x")

    def test_fresh_build_dir_only_stamps(self):
        self.pin("1")
        r = self.run_script()
        self.assertEqual((r.returncode, r.stdout), (0, ""))
        self.assertTrue((self.dd / ".rpgp-pin").exists())

    def test_unchanged_pin_keeps_caches_and_prints_nothing(self):
        self.pin("1"); self.run_script(); self.populate()
        r = self.run_script()
        self.assertEqual(r.stdout, "")
        self.assertTrue(self.pcm.exists() and self.mc.exists())

    def test_changed_pin_clears_only_module_caches_with_one_line(self):
        self.pin("1"); self.run_script(); self.populate()
        self.pin("2")
        r = self.run_script()
        self.assertEqual(len(r.stdout.splitlines()), 1)
        self.assertFalse(self.pcm.exists() or self.mc.exists())
        self.assertTrue(self.other.exists())
        self.populate()
        self.assertEqual(self.run_script().stdout, "")  # stamp updated
        self.assertTrue(self.pcm.exists())

    def test_existing_build_without_stamp_is_cleared(self):
        self.pin("1"); self.populate()
        self.assertEqual(len(self.run_script().stdout.splitlines()), 1)
        self.assertFalse(self.pcm.exists())

    def test_other_package_change_does_not_clear(self):
        self.pin("1"); self.run_script(); self.populate()
        self.yml.write_text((YML % "1").replace("aaa", "bbb"))
        self.assertEqual(self.run_script().stdout, "")
        self.assertTrue(self.pcm.exists())

    def test_missing_pin_fails(self):
        self.yml.write_text("packages:\n  GRDB:\n    revision: a\n")
        self.assertNotEqual(self.run_script().returncode, 0)


if __name__ == "__main__":
    unittest.main()
