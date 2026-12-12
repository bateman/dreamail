# Releasing DreaMail

DreaMail ships as a signed `.app` published to **GitHub Releases**.

**This fork's release channel is `dreamail-app/dreamail`** (DEC-160; the
repository moved there from `bateman/dreamail` on 12 December 2026, and GitHub
redirects the old path, so never create a new `bateman/dreamail`). The in-app
updater reads it from the `DREAMAIL_UPDATE_CHANNEL` build setting
(`OWNER/REPO`). `Config/Signing.xcconfig` leaves it empty, so a clone, CI and
every Debug build never check for, download or install updates. The owner
sets it in the git-ignored `Config/Local.xcconfig` only, never in a tracked
file:

```
DREAMAIL_UPDATE_CHANNEL = dreamail-app/dreamail
```

With it set, a **Release** build (`make install`, `make release`) checks that
repo about once a day and surfaces an **Update app** button (sidebar +
Settings → Updates) when a newer version exists. The Debug build ("DreaMail
Debug", `make run`) never does: `project.yml` empties the channel for Debug,
and a target setting overrides the xcconfig. The publisher is pinned by the
running app's Team ID (the owner's Personal Team); anti-rollback is the tag
being newer plus the zipped app's version equalling the tag. Cutting a
release = building Release, zipping the app, and creating a GitHub release
tagged `v<version>`.

Shipping builds (`make install`, `make release`) turn on AI and the MCP
server, OpenPGP, Google Calendar and Google Chat, and check them in the
built app. No AI provider or key is built in: the zip is public, and each
user sets providers and keys in Settings at runtime.

There are three "apps" the Makefile can produce — don't confuse them:

| Command | Config | What it is |
|---|---|---|
| `make run` | Debug | Throwaway **"DreaMail Debug"** with isolated data. For eyeballing a change. Never shipped. |
| `make install` | Release | Installs the real **DreaMail.app** into `/Applications` (your daily driver). Local only — does **not** publish. |
| `make release` | Release | Builds Release, zips it, and **publishes a GitHub release** everyone's updater sees. |

`make install` is "ship it to my machine." `make release` is "ship it to
everyone." This doc is about `make release`.

## Prerequisites (one-time)

- **macOS 27 and Xcode 27+**: the app's deployment target is macOS 27.0.
  A copy already shipped with an update channel, built for an older
  macOS, only learns about the change if it has the minimum-OS check
  (`UpdateChecker`: an update whose `LSMinimumSystemVersion` is newer than
  the running macOS is not installed; the release page opens instead). Any
  such copy without that check would need a bridge release, built on the
  old target, that adds it first. Every copy built since the channel was set
  has the check.
- **`gh` CLI authenticated** with push access to `dreamail-app/dreamail`, the
  same `OWNER/REPO` the built app's `DREAMAIL_UPDATE_CHANNEL` names.
  `make release` refuses when the built app's channel differs from
  `gh repo view --json nameWithOwner -q .nameWithOwner`:
  ```sh
  gh auth status
  ```
- **`xcodegen`** installed (`brew install xcodegen`) — the Makefile regenerates
  the project from `project.yml` on every build.
- **Signing**: `Config/Local.xcconfig` (git-ignored) must define
  `DEVELOPMENT_TEAM` with a valid signing identity in the keychain. The
  standard setup here is the **free Personal Team** ("Apple Development"
  certificate, no paid program) — see [Signing tiers](#signing-tiers). Run
  `make signing-doctor` to check. Pure ad-hoc (no team at all) is refused:
  an ad-hoc signature provides no publisher identity for the updater.
- **Dependencies**: GRDB/SQLCipher is pinned by commit in `project.yml`.
  `make release` checks that pin and deletes
  `build/ddship.noindex/SourcePackages` before building, so the shipped
  binary is downloaded again and SwiftPM verifies its checksum. Provenance,
  licences and upgrade steps are in [DEPENDENCIES.md](DEPENDENCIES.md). A
  published build should carry the GRDB (MIT) and SQLCipher (BSD 3-Clause)
  notices.

## Release checklist

1. **Be on `main`, up to date, clean tree.**
   ```sh
   git checkout main && git pull
   git status            # expect: nothing to commit, working tree clean
   ```
   In a fresh worktree run `make gen` once first: it links the main
   checkout's `Config/Local.xcconfig` in, and without it the build has no
   team and no channel.

2. **Bump the version.** `MARKETING_VERSION` in [`project.yml`](../project.yml)
   is the single source of truth (the Makefile reads it for the tag and zip
   name). Bump it following semver — e.g. `0.1.0` → `0.1.1` for fixes, `0.2.0`
   for features.
   ```sh
   # edit project.yml:  MARKETING_VERSION: 0.2.0
   ```
   The build number (`CFBundleVersion`) is not edited by hand: the Makefile
   sets it to the commit count of HEAD at every build, with the short commit
   hash and date, and About shows them (DEC-159). The updater compares only
   `MARKETING_VERSION`.

3. **Commit the bump — and push it before step 4.**
   ```sh
   git add project.yml
   git commit -m "Release v0.2.0"
   git push
   ```
   The push is not optional. `gh release create` tags whatever the *remote's*
   `main` currently points at, not your local HEAD, so releasing with the bump
   still unpushed publishes a correct zip under a tag whose source still says
   the old version — anyone building from the tag gets the previous release.
   If that happens, redo it: `gh release delete v0.2.0 --cleanup-tag`, push,
   then re-create the release from the artifacts already in
   `build/ddship.noindex/Build/Products/Release/` (the `make release` build
   directory — **not** `build/dd.noindex`, which holds the arm64-only
   `make install` build).

4. **Cut the release.** `make release` runs the full test suite first, then
   builds Release, zips the app, packs the installer DMG, writes
   **SHA256SUMS** (both files), and creates the GitHub release. It will refuse to proceed if tests fail.
   ```sh
   make release ACCEPT_SIGNER_ADDRESS=1
   ```
   `ACCEPT_SIGNER_ADDRESS=1` is needed while the signing certificate's name
   contains an e-mail address (an Apple Development certificate is usually
   named after the Apple ID): that name is embedded in every public release
   zip. The owner accepted it (DEC-160); without the flag `make release`
   refuses, and it never prints the name. A certificate whose name contains
   no e-mail address needs no flag.

   This runs, in order:
   - `make test` (gate — must pass)
   - `make ui-test-ci` (gate — must pass): the CI workflow on GitHub for the
     pushed commit, UI smoke tests included (three shards, as three parallel
     jobs). A run that already passed in full on that commit counts, usually
     the run of the push to `main`; otherwise it starts a manual run and waits
     for the result: about fifteen minutes, plus the time the macOS runners
     take to start.
   - `xcodebuild ... -configuration Release` into `build/ddship.noindex`
     (with Distribution entitlements, via `DREAMAIL_APP_ENTITLEMENTS`)
   - artifact checks, which stop the release before anything is published:
     the embedded relauncher exists, is signed, and is not sandboxed; the
     app passes `codesign --verify --deep --strict`; its
     `CFBundleShortVersionString` equals the tag version; its Team ID equals
     `DEVELOPMENT_TEAM`; its `DreaMailUpdateChannel` equals the repository
     `gh` publishes to; AI, OpenPGP, Calendar and Chat are on; the signing
     certificate's name contains no e-mail address, or it was accepted with
     `ACCEPT_SIGNER_ADDRESS=1`. None of these need Developer ID or
     notarization.
   - `ditto -c -k --keepParent DreaMail.app DreaMail-<version>.zip`
   - `DreaMail-<version>.dmg`: the same app next to an `Applications` link,
     volume "DreaMail", made with `hdiutil create -format ULFO` and checked
     with `hdiutil verify`. People install from it; the updater only uses
     the zip. The DMG is not signed or notarized (DEC-211, until #406);
     `make dmg` packs the `make build` app the same way, without releasing.
   - `shasum -a 256 DreaMail-<version>.zip DreaMail-<version>.dmg > SHA256SUMS`
   - `gh release create v<version> DreaMail-<version>.zip DreaMail-<version>.dmg SHA256SUMS --generate-notes`
   - `make tap-bump`: commits the new cask to a local clone of the Homebrew
     tap (step 6). It does not push.

5. **Verify.**
   ```sh
   gh release view v0.2.0 --web     # zip, dmg and SHA256SUMS attached
   cat build/ddship.noindex/Build/Products/Release/SHA256SUMS
   ```
   Running apps pick it up within ~a day, or immediately via **Settings →
   Updates → Check for Updates**. The updater downloads the zip (refused past
   200 MB, counted on the bytes received), checks SHA-256 against
   `SHA256SUMS` (required, at most 64 KB), extracts with the entry count and
   unpacked size capped (20,000 entries, 1 GB: checked on the zip's
   directory first, then on what is actually written, stopping `ditto` past
   either), then verifies code signature / Team ID / notarization before
   swapping the bundle over the running app and relaunching
   (`UpdateInstaller.swift`). Only a declined permission grant or a failed
   swap falls back to revealing the app in Finder.

   The **first** in-place update asks once for access to `/Applications`
   (the app is sandboxed); later updates reuse the grant.

   Once the installed app has updated itself, do not run `make install` over
   it: that replaces it with a local build of whatever commit you are on,
   possibly older than the release, and a different bundle from the one the
   update grant was given for. Let the updater install releases.

6. **Push the Homebrew tap.** `make release` ends with `make tap-bump`: it
   clones or updates [dreamail-app/homebrew-tap](https://github.com/dreamail-app/homebrew-tap)
   in `build/homebrew-tap`, writes `Casks/dreamail.rb` from
   [`packaging/homebrew/dreamail.rb.in`](../packaging/homebrew/dreamail.rb.in)
   with the version and the DMG's sha256 from the release's own
   `SHA256SUMS` (downloaded with `gh release download`), and commits it as
   `dreamail <version>` (author `bateman@users.noreply.github.com`). It
   skips drafts and pre-releases, does nothing when the tap already has
   this version, and refuses when only one of the two lines would change.
   It never pushes (DEC-212); check the commit, then push it yourself:
   ```sh
   git -C build/homebrew-tap show --stat
   git -C build/homebrew-tap push origin main
   ```
   For a release that is already out, `make tap-bump` alone does the same
   (version from `project.yml`). Users then get it with
   `brew install --cask dreamail-app/tap/dreamail`; the cask has
   `auto_updates true`, so `brew upgrade` leaves updates to the app's own
   updater. The tap's README is
   [`packaging/homebrew/TAP-README.md`](../packaging/homebrew/TAP-README.md).

## Tag & version rules

- **Tag format is `v<MARKETING_VERSION>`** (e.g. `v0.2.0`) — `make release`
  derives it automatically. Don't create the tag by hand.
- The updater compares `MARKETING_VERSION` strings, so **the version must
  strictly increase** or existing installs won't offer the update.
- The updater also refuses a release whose **zipped app's
  `CFBundleShortVersionString` doesn't equal the tag** — that pin is what
  stops a repo takeover from republishing an old signed build under a higher
  tag. `make release` derives the tag from `MARKETING_VERSION`, so this only
  bites if a zip is attached by hand.
- **One release per version.** `gh release create` fails if `v<version>`
  already exists — if you need to redo a release, delete the old one first
  (`gh release delete v0.2.0 --cleanup-tag`) or bump to a new version (cleaner).

## Signing tiers

`make release` picks a tier automatically from what's in the keychain:

### Tier 1 — free Personal Team (the standard path here)

This is how this fork's releases ship. No paid Apple Developer Program
needed. `Config/Local.xcconfig`:

```
CODE_SIGN_STYLE = Automatic
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_IDENTITY = Apple Development
DREAMAIL_UPDATE_CHANNEL = dreamail-app/dreamail
```

The build is signed with the free "Apple Development" certificate (get one by
signing into Xcode → Settings → Accounts with any Apple ID; no membership
required). No notarization happens or is required. Trust model:

- **Your own installs update seamlessly** — the in-app updater accepts
  Apple Development-signed updates as long as the **Team ID matches** the
  running install ("Team ID continuity" in `UpdateChecker.swift`).
- **Other people's Macs** will get Gatekeeper warnings on the downloaded
  binary; building from source is the supported path for them (per README).

If `make release` says "Refusing release: no valid signing identity", the
usual causes are: the Apple Development cert expired (open Xcode →
Settings → Accounts → Manage Certificates and it auto-renews), or
`Config/Local.xcconfig` is missing on this machine (it's git-ignored —
recreate it with the block above).

### Tier 2 — Developer ID + notarization (optional, paid program)

If a "Developer ID Application" identity for the team exists in the keychain,
`make release` automatically switches to Manual Developer ID signing and
notarizes + staples before publishing (requires a stored
`DreaMail-notary` keychain profile). This makes the binary Gatekeeper-clean
for strangers. Setup:

1. In `Config/Local.xcconfig`, use a Developer ID identity:
   ```
   CODE_SIGN_STYLE = Manual
   DEVELOPMENT_TEAM = XXXXXXXXXX
   CODE_SIGN_IDENTITY = Developer ID Application
   ```
   Keep `ENABLE_HARDENED_RUNTIME` on (it already is in `project.yml`).
   **`make release` / `make install` automatically pass
   `DREAMAIL_APP_ENTITLEMENTS=…/DreaMail.Distribution.entitlements`** when a
   valid signing identity exists for `DEVELOPMENT_TEAM`, so library
   validation stays ON for shipping builds. (Ad-hoc CI/Debug still use the
   looser entitlements so the separately-signed GRDB framework can load.)
   Do not set `CODE_SIGN_ENTITLEMENTS` yourself: in `Config/Local.xcconfig`
   it has no effect (`project.yml` overrides it per target), and on the
   `xcodebuild` command line it applies to every target and sandboxes the
   relauncher.
2. **Store notarization credentials** once so `make release` can notarize
   automatically:
   ```sh
   xcrun notarytool store-credentials DreaMail-notary \
     --apple-id <you@example.com> --team-id XXXXXXXXXX --password <app-specific-pw>
   ```
   With the Developer ID identity and this profile in place, `make release`
   notarizes and staples the app before zipping — no manual steps.

Each user still needs their own Google OAuth client (see the README) — no
client secrets are ever committed. Building from source remains a first-class
path regardless of signing.

## Troubleshooting

- **`make release` stops at tests** — a test failed; the release is aborted
  before anything is published. Fix, commit, re-run.
- **"There is no XCFramework found at …" pointing at an old path** — the
  DerivedData cache went stale (e.g. the repo directory was moved/renamed).
  Fix: `rm -rf build/dd.noindex build/ddship.noindex` and re-run; packages
  re-resolve on the next build.
- **"Refusing release: no valid signing identity"** — see
  [Signing tiers](#signing-tiers); usually a missing `Config/Local.xcconfig`
  or an expired Apple Development cert (in a worktree, run `make gen`). A
  paid Developer ID is **not** required.
- **"Refusing release: the built app's update channel is …"** — add
  `DREAMAIL_UPDATE_CHANNEL = dreamail-app/dreamail` to `Config/Local.xcconfig`
  (or run `make gen` in a fresh worktree), then re-run.
- **`gh release create` says the release exists** — you already released this
  version. Bump `MARKETING_VERSION` and try again, or delete the old release.
- **Updater doesn't offer the new version** — confirm the new
  `MARKETING_VERSION` is strictly greater than the installed one and is
  digits and dots only (a suffixed tag such as `v0.6.0-beta.1` is never
  offered), the release isn't marked draft/prerelease, and the `.zip` asset
  is attached
  (`gh release view v<version>`).
- **"crash on launch — different Team IDs"** — hardened runtime + library
  validation rejecting the ad-hoc-signed GRDB framework. Already handled by
  `com.apple.security.cs.disable-library-validation` in the dev entitlements
  (`Sources/DreaMail/DreaMail.entitlements`, used by ad-hoc builds); if you
  changed signing, make sure the app and its embedded frameworks share a team.
