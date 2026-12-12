"""scripts/tap_bump.py: the cask carries the release's version and DMG sha256,
refuses a missing or malformed sha, and commits to a throwaway tap clone
only when both lines change.

    python3 -m unittest discover -s scripts/tests -v
"""

from __future__ import annotations

import importlib.util
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "tap_bump.py"
spec = importlib.util.spec_from_file_location("tap_bump", SCRIPT)
tap_bump = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tap_bump)

SHA_DMG = "a" * 64
SHA_ZIP = "b" * 64
SUMS = f"{SHA_ZIP}  DreaMail-1.2.3.zip\n{SHA_DMG}  DreaMail-1.2.3.dmg\n"


class CaskTextTests(unittest.TestCase):
    def test_version_sha_and_url(self):
        text = tap_bump.cask_text("1.2.3", tap_bump.dmg_sha(SUMS, "1.2.3"))
        self.assertIn('version "1.2.3"', text)
        self.assertIn(f'sha256 "{SHA_DMG}"', text)
        self.assertIn('url "https://github.com/dreamail-app/dreamail/releases/download/'
                      'v#{version}/DreaMail-#{version}.dmg"', text)
        self.assertNotIn("@VERSION@", text)
        self.assertNotIn("@SHA256@", text)

    def test_missing_or_malformed_sha_refused(self):
        with self.assertRaisesRegex(ValueError, "lists no DreaMail-1.2.4.dmg"):
            tap_bump.dmg_sha(SUMS, "1.2.4")
        with self.assertRaisesRegex(ValueError, "malformed sha256"):
            tap_bump.dmg_sha("xyz  DreaMail-1.2.3.dmg\n", "1.2.3")
        for sha in ("", "A" * 64, "a" * 63, 'a" ; system "x'):
            with self.assertRaises(ValueError):
                tap_bump.cask_text("1.2.3", sha)
        with self.assertRaises(ValueError):
            tap_bump.cask_text('1.2.3"', SHA_DMG)


class MainTests(unittest.TestCase):
    def run_main(self, tap, version, sums):
        sums_file = tap.parent / "SHA256SUMS"
        sums_file.write_text(sums)
        with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            return tap_bump.main(["tap_bump.py", version, str(sums_file), str(tap)])

    def test_commits_once_then_noop_and_refuses_half_change(self):
        with tempfile.TemporaryDirectory() as tmp:
            tap = Path(tmp) / "tap"
            subprocess.run(["git", "init", "-q", "-b", "main", str(tap)], check=True)
            self.assertEqual(self.run_main(tap, "1.2.3", SUMS), 0)
            log = tap_bump.git(tap, "log", "--format=%ae %s%n%b")
            self.assertEqual(log.strip(), "bateman@users.noreply.github.com dreamail 1.2.3")
            self.assertIn('version "1.2.3"', (tap / "Casks/dreamail.rb").read_text())
            # Same release again: nothing new.
            self.assertEqual(self.run_main(tap, "1.2.3", SUMS), 0)
            # Same version, another DMG: refused, nothing written.
            self.assertEqual(self.run_main(tap, "1.2.3", SUMS.replace(SHA_DMG, "c" * 64)), 1)
            # An older release (an old checkout): refused, no downgrade.
            older = SUMS.replace("1.2.3", "1.2.2").replace(SHA_DMG, "d" * 64)
            self.assertEqual(self.run_main(tap, "1.2.2", older), 1)
            self.assertEqual(tap_bump.git(tap, "rev-list", "--count", "HEAD").strip(), "1")
            self.assertEqual(tap_bump.git(tap, "status", "--porcelain"), "")


if __name__ == "__main__":
    unittest.main()
