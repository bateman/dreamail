#!/usr/bin/env python3
"""Write Casks/dreamail.rb into a local clone of the Homebrew tap and commit it.

    python3 scripts/tap_bump.py <version> <SHA256SUMS> <tap dir>

The cask comes from packaging/homebrew/dreamail.rb.in, with the version and
the DMG's sha256 from the release's SHA256SUMS. Commits only when both the
version and the sha256 change; does nothing when neither does. Never pushes:
it prints the push command (DEC-212). `make tap-bump` calls it.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

TEMPLATE = Path(__file__).resolve().parent.parent / "packaging/homebrew/dreamail.rb.in"
AUTHOR_NAME = "bateman"
AUTHOR_EMAIL = "bateman@users.noreply.github.com"
VERSION_RE = re.compile(r"\d+(\.\d+){1,3}")
SHA_RE = re.compile(r"[0-9a-f]{64}")


def dmg_sha(sums: str, version: str) -> str:
    """The sha256 that `shasum -a 256` wrote for DreaMail-<version>.dmg."""
    name = f"DreaMail-{version}.dmg"
    for line in sums.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].lstrip("*") == name:
            if not SHA_RE.fullmatch(parts[0]):
                raise ValueError(f"malformed sha256 for {name}: {parts[0]!r}")
            return parts[0]
    raise ValueError(f"SHA256SUMS lists no {name}")


def cask_text(version: str, sha: str, template: str | None = None) -> str:
    if not VERSION_RE.fullmatch(version):
        raise ValueError(f"malformed version: {version!r}")
    if not SHA_RE.fullmatch(sha):
        raise ValueError(f"malformed sha256: {sha!r}")
    text = TEMPLATE.read_text() if template is None else template
    return text.replace("@VERSION@", version).replace("@SHA256@", sha)


def stanza(text: str, key: str) -> str | None:
    match = re.search(rf'^\s*{key} "([^"]*)"', text, re.M)
    return match.group(1) if match else None


def git(tap: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(tap), *args], check=True,
                          capture_output=True, text=True).stdout


def main(argv: list[str]) -> int:
    if len(argv) != 4:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    version, sums_path, tap = argv[1], Path(argv[2]), Path(argv[3]).resolve()
    try:
        new = cask_text(version, dmg_sha(sums_path.read_text(), version))
    except (OSError, ValueError) as error:
        print(f"Refusing tap bump: {error}", file=sys.stderr)
        return 1
    cask = tap / "Casks/dreamail.rb"
    old = cask.read_text() if cask.exists() else ""
    changed = [key for key in ("version", "sha256") if stanza(old, key) != stanza(new, key)]
    if not changed:
        print(f"Tap already at dreamail {version}: nothing to commit.")
        return 0
    if len(changed) == 1:
        print(f"Refusing tap bump: only the {changed[0]} line would change "
              f"(version {stanza(old, 'version')} -> {version}); the release assets "
              "and the tap disagree.", file=sys.stderr)
        return 1
    old_version = stanza(old, "version")
    if old_version and VERSION_RE.fullmatch(old_version) and \
            tuple(map(int, version.split("."))) < tuple(map(int, old_version.split("."))):
        print(f"Refusing tap bump: the tap is at {old_version}, newer than {version}.",
              file=sys.stderr)
        return 1
    if git(tap, "status", "--porcelain"):
        print(f"Refusing tap bump: {tap} has uncommitted changes.", file=sys.stderr)
        return 1
    cask.parent.mkdir(exist_ok=True)
    cask.write_text(new)
    git(tap, "add", "Casks/dreamail.rb")
    git(tap, "-c", f"user.name={AUTHOR_NAME}", "-c", f"user.email={AUTHOR_EMAIL}",
        "commit", "-q", f"--author={AUTHOR_NAME} <{AUTHOR_EMAIL}>",
        "-m", f"dreamail {version}")
    print(f"Committed dreamail {version} in {tap} (not pushed). Push it with:")
    print(f"  git -C {tap} push origin main")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
