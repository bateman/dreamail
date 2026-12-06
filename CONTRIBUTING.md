# Contributing to DreaMail

Thanks for your interest! DreaMail is a native macOS Gmail client built with
SwiftUI, the Gmail REST API, and GRDB/SQLCipher.

## Getting set up

```sh
brew install xcodegen
make hooks     # pre-commit runs the tests; post-merge removes merged branches and worktrees
make test      # generate the project + run the unit tests
make ui-test   # launch the fictional inbox and smoke-test the core UI
make build     # build the app
make run       # open the isolated Debug app with your real account (needs signing)
make demo      # same app with fictional demo mail (no signing needed)
make checks    # shellcheck + Python script tests + CI pin checks (no Xcode)
```

A pull request does not edit `CHANGELOG.md`, `docs/piano-sviluppo.md` or
`docs/registro-decisioni.md` directly: it writes its entries to
`docs/pending/<branch-with-dashes>.md` (format in
[`docs/pending/README.md`](docs/pending/README.md)), and a consolidation pull
request folds them in with `make docs-collect`.

The Xcode project is **generated** from [`project.yml`](project.yml) by
xcodegen — it is git-ignored, so never commit `DreaMail.xcodeproj`. Edit
`project.yml` (targets, settings, dependencies) and re-run `xcodegen generate`.

Signing defaults to portable ad-hoc; see
[`Config/Signing.xcconfig`](Config/Signing.xcconfig) to use your own team.

## The test gate

`make test` must pass before every commit (the pre-commit hook enforces this
locally, and CI runs it on every push to `main` and every pull request).
CI skips the macOS build and tests when a change into `main` touches only
files that neither the build nor a test reads: `docs/`, `reviews/`,
`.claude/`, `CHANGELOG.md` and `CLAUDE.md` (`.github/scripts/needs-build.py`).
So judge a commit on `main` by its own run (`gh run list --commit <sha>`):
a docs-only commit after a red one has a green run.
`make ui-test` is a separate CI job for launch, demo navigation, compose, and
Settings. It runs as two parallel jobs of about eleven minutes each, in every
CI run that builds: pull requests, pushes to `main`, releases and manual runs.
A pull request's merge gate is one green full run on its exact head commit:
its `pull_request` run, or, when none starts within about five minutes (a
merge conflict, a pull request opened with `GITHUB_TOKEN`), one manual run
(`make ui-test-ci`, or `gh workflow run ci.yml --ref BRANCH`). Do not start a
manual run while a pull request run for the same head is queued or running:
the two share a concurrency group, so the later one cancels the earlier, and
a cancelled run never counts. `make ui-test-ci` reuses a run that already
passed in full on the commit instead of starting another; `make release`
calls it on `main`, where the push run usually is one. A newer push to the
same branch cancels the run it replaces; runs on `main` and for a release are
never cancelled. The app it
tests is built as `io.github.bateman.DreaMail.uitest`, with its own sandbox
container (locally under `build/dduitest.noindex`), and clears only its own
settings and database: a local run never touches the Debug app you use with
`make run`, nor the installed one. Run the UI tests only through
`make ui-test`: from Xcode (Cmd+U) or a plain `xcodebuild test` they build
the Debug app, which quits at launch under a UI test. Tests live in
`Tests/DreaMailTests` and cover the non-UI core: message/MIME parsing, the
DB schema and migrations, thread derivation, search-query parsing, and
send-scheduling. The test target is **hostless** — it compiles `Gmail/`,
`Store/`, `Auth/`, MCP helpers, and `Support/` by directory (app-only files
are excluded in `project.yml`), so it needs no app host, Keychain, or network.
Do not add individual production files to the test target; put new domain
code in those folders. Longer term this set becomes a Swift package both
targets import. When you touch parser/DB/search/sync-derivation logic, add or
update a test.

DreaMail requires macOS 27, so every macOS CI job (build, unit tests, UI
shards) runs on the `xcode-27` image with Xcode 27.2 (`DEVELOPER_DIR`),
warnings as errors; an app built for macOS 27 cannot run its tests on an
older runner. That image may have fewer machines than `macos-26` had, so a
job can wait longer for a runner.

### UI tests on macOS 27

Two behaviours of macOS 27 (Xcode 27.2) the suite allows for:

- `XCUICoordinate.press(forDuration:thenDragTo:)` does not drag;
  `click(forDuration:thenDragTo:)` does. Every drag goes through
  `XCUICoordinate.drag(to:)` (`UITestWait.swift`), which clicks and holds
  the mouse down 1 s (`dragHold`) before it moves: a split view handles the
  mouse down only when the app gets to it, and a drag that is over by then
  moves nothing.
- AppKit keeps split-view widths and window frames (the `NSSplitView` autosave
  and the `NSWindow Frame` entries) from one UI-test launch to the next.
  `UITestLaunchDefaults` clears those two kinds of key too (the rest of
  AppKit's `NS…` and `Apple…` keys stay), so every launch opens at the
  default layout; a test that relaunches to read a saved frame sets
  `DREAMAIL_UI_TEST_KEEP_DEFAULTS=1` on that launch.

The Calendar side panel's UI job (*UI tests with Google Calendar on*,
`make ui-test UI_CALENDAR=1`) runs on the same image, on every event. So
does the Google Chat panel's (*UI tests with Google Chat on*,
`make ui-test UI_CHAT=1`, classes in `Tests/DreaMailUITests/ChatSwitch/`),
and the same job runs the AI features' classes in
`Tests/DreaMailUITests/AISwitch/` (`UI_CHAT=1` also builds with
`DREAMAIL_AI_FEATURES=YES`; the UI-test build answers with its fake model,
`DemoLLM`, never the network).

## Code layout

```
Sources/DreaMail/
  App/        app entry + MailStore (observable UI state) and MailStore+*
              command extensions (sync, mutations, compose, reminders, AI,
              accounts)
  Auth/       OAuth (PKCE, loopback listener)
  Gmail/      GmailClient, SyncEngine, MessageParsing/MIME
  Store/      Database (GRDB models, migrations, SQLCipher)
  Support/    domain helpers and command policy (AccountLifecycle, AITriage,
              LocalReminders, ComposeDrafts, SearchQuery, …)
  UI/         SwiftUI views (ContentView, ThreadList/Detail, Compose, …)
```

`MailStore` is the observable state hub. Put new command/service work in a
`MailStore+…` extension or a Support policy type — do not grow the main
class, and do not add per-view MVVM objects.

## Conventions

- Swift 5.10, macOS 27 deployment target.
- Prefer parameterized SQL (never string-interpolate user input into queries).
- Anything that renders or executes untrusted mail content must stay sandboxed
  (see the WKWebView setup in `UI/ThreadDetailView.swift` and the [Security
  section of the README](README.md#security)).
- Keep secrets in the Keychain; never log tokens or message bodies.

## Pull requests

- Keep PRs focused; describe the user-facing change.
- Make sure `make test` passes and the app builds.
- For UI changes, a screenshot or short GIF helps a lot.
