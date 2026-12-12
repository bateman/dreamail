# DreaMail — build/test entrypoints.
#
# Two apps come out of this project, and they are deliberately kept separate:
#
#   TESTING → `make run`      builds Debug and launches it. Shows up as
#                             "DreaMail Debug" (io.github.bateman.DreaMail.debug)
#                             with its own isolated data — throwaway, can't touch
#                             the real app. This is what you build to eyeball a change.
#   REAL    → `make install`  builds Release and installs "DreaMail" into
#                             /Applications. This is your daily driver.
#
#   make test      is the gate: run it before every commit (the pre-commit
#                  hook from `make hooks` does it).
#   make ui-test   is CI-only locally: XCUITest hijacks the desktop. GitHub
#                  runs it in every CI run (`make ui-test-ci` starts one).
#                  Locally it refuses unless UI_TEST_LOCAL=1.
#   make build     just compile the test (Debug) app; don't launch it.
#   make checks    the Linux CI checks: workflow/package pins, the Python
#                  tests of the scripts (`make script-tests`), shellcheck
#                  (`make shellcheck`) and the pending doc fragments
#                  (`make docs-check`). No Xcode needed.
#   make precheck  before every push from a session: the unit-test target's
#                  membership, the source rules some unit tests enforce, and
#                  the docs, workflow and shared-docs checks, in seconds on
#                  Linux (scripts/precheck.py). Push only when it passes.
#   make docs-collect  fold the docs/pending/ fragments into CHANGELOG.md,
#                  the plan and the decision register (consolidation PR).
#   make dmg       pack the app `make build` made into build/DreaMail-<version>.dmg
#                  the way `make release` packs the Release app
#                  (DMG_APP=<path> packs another app); publishes nothing.
#   make release   build Release, zip the app and pack a DMG, publish a
#                  GitHub release
#                  (only Release builds with DREAMAIL_UPDATE_CHANNEL set in
#                  Config/Local.xcconfig look at them; Debug never does).
#   make tap-bump  commit the published release's cask into build/homebrew-tap
#                  (run by `make release`); prints the push, never pushes.
#
# All build output lands in ./build/dd.noindex (git-ignored). The `.noindex`
# suffix is the one mechanism macOS reliably honors: Spotlight skips any path
# with a `.noindex` component (it's how Xcode hides its own Index.noindex), so
# throwaway Debug/Release builds never show up in the launcher or search. You
# launch the test app via `make run`; only the real /Applications app is indexed.
# `make clean` reclaims it all.

# xcodebuild folds the caller's PATH into its task signatures: a different
# PATH re-runs every Ld and CodeSign task, so builds from different shells
# (conda vs plain vs an agent) endlessly invalidate each other's incremental
# state. Pin PATH so every shell produces the same build graph.
export PATH := /opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

PROJECT = DreaMail.xcodeproj
# Single source of truth for the version: MARKETING_VERSION in project.yml.
# First match only — the app's. Without `exit`, a MARKETING_VERSION on any
# other target would silently make this "0.4.4 1.0" and take the whole release
# down at the ditto step.
VERSION = $(shell awk '/MARKETING_VERSION:/ {print $$2; exit}' project.yml)
# Build identity shown in About (DEC-159), set before signing: build number =
# commit count of HEAD, plus its short hash and commit date. A shallow clone
# counts wrong, so it passes 0 (unknown); without git only the defaults in
# Config/Signing.xcconfig remain. Never fails the build.
BUILD_NUMBER = $(or $(if $(filter false,$(shell git rev-parse --is-shallow-repository 2>/dev/null)),$(shell git rev-list --count HEAD 2>/dev/null)),0)
BUILD_ID_FLAGS = DREAMAIL_BUILD_NUMBER=$(BUILD_NUMBER) \
	DREAMAIL_COMMIT=$(shell git rev-parse --short HEAD 2>/dev/null) \
	DREAMAIL_COMMIT_DATE=$(shell git log -1 --no-show-signature --format=%ct 2>/dev/null)
# Derived data path — the .noindex suffix keeps every product out of Spotlight.
DD = build/dd.noindex
# Pin arch so xcodebuild doesn't warn about multiple matching destinations
# (arm64 + x86_64 "My Mac" on Apple Silicon).
DESTINATION = platform=macOS,arch=$(shell uname -m)
DEBUG_APP = $(DD)/Build/Products/Debug/DreaMail Debug.app
# `make ui-test` builds the Debug app under its own bundle id, so the app under
# test has its own sandbox container (defaults, window state, database) and can
# never read or wipe the daily Debug app's (io.github.bateman.DreaMail.debug).
# project.yml routes it through DREAMAIL_DEBUG_BUNDLE_ID; the app checks it
# (UITestIdentity.swift) before any UI-test reset. A unit test keeps the three
# in step.
UI_TEST_BUNDLE_ID = io.github.bateman.DreaMail.uitest
# Locally the UI-test build gets a DerivedData of its own, so it never replaces
# the daily "DreaMail Debug.app" under $(DD) with the UI-test identity. A GitHub
# runner has no daily app and restores its build cache into $(DD). Keyed on
# GITHUB_ACTIONS, not CI: a local CI=true must not touch the daily app.
UI_DD = $(if $(filter true,$(GITHUB_ACTIONS)),$(DD),build/dduitest.noindex)
UI_APP = $(UI_DD)/Build/Products/Debug/DreaMail Debug.app
# A separate UI_DD still shares $(DD)'s Swift package checkouts.
UI_PACKAGE_FLAGS = $(if $(filter $(DD),$(UI_DD)),,-clonedSourcePackagesDirPath $(DD)/SourcePackages)
# Always ad-hoc: the UI tests run the fictional inbox and never touch the
# Keychain, and a personal team's automatic signing would want a profile for
# the extra bundle id. CI's tracked Config/Signing.xcconfig already says this.
UI_TEST_SIGN_FLAGS = CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
RELEASE_APP = $(DD)/Build/Products/Release/DreaMail.app
RELEASE_DIR = $(DD)/Build/Products/Release
# `make release` builds the same Release configuration as `make install`, but
# with different build settings (universal vs arm64-only, whole-module vs
# incremental, Distribution entitlements). xcodebuild folds settings into its
# task signatures, so sharing one derived-data path means every
# install→release→install alternation is a FULL rebuild of both. A separate
# path keeps `make install` at its ~5-12s incremental cost across releases.
SHIP_DD = build/ddship.noindex
SHIP_APP = $(SHIP_DD)/Build/Products/Release/DreaMail.app
SHIP_DIR = $(SHIP_DD)/Build/Products/Release
ZIP_NAME = DreaMail-$(VERSION).zip
DMG_NAME = DreaMail-$(VERSION).dmg
# notarytool keychain profile used by `make release` (see release recipe).
NOTARY_PROFILE ?= DreaMail-notary
# Real-account builds need a stable identity. Apple's free Personal Team is
# sufficient; the paid Developer Program is only needed for distribution.
# Ad-hoc builds are deliberately limited to compilation and the fictional demo:
# their designated requirement changes on every rebuild, which makes macOS ask
# for Keychain access again.
TEAM = $(strip $(shell awk -F' *= *' '/^DEVELOPMENT_TEAM/ {print $$2; exit}' Config/Local.xcconfig 2>/dev/null | tr -d '\r'))
VALID_SIGNING_IDENTITY = $(if $(strip $(TEAM)),$(shell python3 scripts/check_signing.py $(TEAM) any 2>/dev/null))
VALID_DEVELOPER_IDENTITY = $(if $(strip $(TEAM)),$(shell python3 scripts/check_signing.py $(TEAM) developer_id 2>/dev/null))
ifeq ($(VALID_SIGNING_IDENTITY),yes)
DEBUG_SIGN_FLAGS =
INSTALL_SIGN_FLAGS = DREAMAIL_APP_ENTITLEMENTS=Sources/DreaMail/DreaMail.Distribution.entitlements
else
DEBUG_SIGN_FLAGS = CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
INSTALL_SIGN_FLAGS = CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
	DREAMAIL_APP_ENTITLEMENTS=Sources/DreaMail/DreaMail.entitlements
endif

.PHONY: bench-build bench-startup bench-memory test ui-test ui-test-ci build run demo install gen icon hooks prune release dmg clean signing-doctor require-stable-signing require-run-signing require-pushed checks script-tests shellcheck docs-collect docs-check emoji-catalog tap-bump

# Refuse to ship an embedded relauncher that inherited the app's sandbox.
# Stripping com.apple.quarantine from the installed update is its entire job,
# the sandbox denies that silently (removexattr returns EPERM and nothing
# checks), and the result is an update that installs and then cannot be
# opened at all — which is exactly what 0.4.3 through 0.4.5 shipped. $(1) is
# the .app to check.
#
# A missing or unsigned helper must fail too. `codesign -d` prints nothing for
# either, so a bare `codesign | grep app-sandbox` reads "not sandboxed" and
# the gate passes — and that version then cannot update itself to the next
# one (relauncherMissing, a manual install for everyone).
define check_relauncher
	@helper="$(1)/Contents/Library/DreaMailRelauncher.app"; \
	if [ ! -f "$$helper/Contents/MacOS/DreaMailRelauncher" ] \
		|| [ ! -x "$$helper/Contents/MacOS/DreaMailRelauncher" ]; then \
		echo "Refusing: no embedded relauncher executable in"; \
		echo "  $$helper"; \
		echo "An app without it installs an update and then cannot restart."; \
		exit 1; \
	fi; \
	if ! entitlements=$$(codesign -d --entitlements - "$$helper" 2>/dev/null); then \
		echo "Refusing: codesign cannot read the embedded relauncher's signature"; \
		echo "  $$helper"; \
		echo "so its sandbox state is unknown."; \
		exit 1; \
	fi; \
	if printf '%s\n' "$$entitlements" | grep -q "app-sandbox"; then \
		echo "Refusing: the embedded relauncher is sandboxed and cannot unquarantine"; \
		echo "the update it installs. Check DREAMAIL_APP_ENTITLEMENTS is used instead of"; \
		echo "a command-line CODE_SIGN_ENTITLEMENTS, which applies to every target."; \
		exit 1; \
	fi
	@echo "Relauncher is embedded and unsandboxed (can unquarantine the update)."
endef

# Check the built artifact the way the in-app updater will, BEFORE it is
# published: the updater rejects a broken signature, a bundle version that
# differs from the tag, and a Team ID that differs from the running install —
# but only on each user's Mac, after the release is already out. None of
# these need Developer ID or notarization; an Apple Development (free Personal
# Team) build passes all three. $(1) is the .app to check.
# AI and the MCP server, OpenPGP, Google Calendar and Google Chat in builds
# that leave this Mac (install, release): always ON (the owner's choice for
# the stable app, DEC-160), passed on the command line so Local.xcconfig
# cannot change them, and each checked in the built app below. The tracked
# Config/Signing.xcconfig keeps them off for Debug builds, CI and anyone who
# clones the repo. No AI provider or key is built in: the user sets them at
# runtime.
SHIP_AI_FEATURES = YES
SHIP_AI_FLAGS = DREAMAIL_AI_FEATURES=$(SHIP_AI_FEATURES)
SHIP_PGP = YES
SHIP_PGP_FLAGS = DREAMAIL_PGP=$(SHIP_PGP)

# The built app must carry exactly the shipped switch value.
define check_ai_switch
	@built=$$(plutil -extract DreaMailAIFeatures raw "$(1)/Contents/Info.plist" 2>/dev/null) || { \
		echo "Refusing: the built app has no DreaMailAIFeatures key in its Info.plist."; \
		exit 1; \
	}; \
	if [ "$$built" != "$(SHIP_AI_FEATURES)" ]; then \
		echo "Refusing: the built app has DreaMailAIFeatures='$$built', but builds that"; \
		echo "leave this Mac ship AI as '$(SHIP_AI_FEATURES)' (SHIP_AI_FEATURES in the Makefile)."; \
		exit 1; \
	fi
	@echo "AI features in the built app: '$(SHIP_AI_FEATURES)'."
endef

# Google Calendar integration (step 4A): ON in shipping builds, as OpenPGP.
SHIP_CALENDAR = YES
SHIP_CALENDAR_FLAGS = DREAMAIL_CALENDAR=$(SHIP_CALENDAR)

define check_calendar_switch
	@built=$$(plutil -extract DreaMailCalendar raw "$(1)/Contents/Info.plist" 2>/dev/null) || { \
		echo "Refusing: the built app has no DreaMailCalendar key in its Info.plist."; \
		exit 1; \
	}; \
	if [ "$$built" != "$(SHIP_CALENDAR)" ]; then \
		echo "Refusing: the built app has DreaMailCalendar='$$built', but builds that"; \
		echo "leave this Mac ship Calendar as '$(SHIP_CALENDAR)' (SHIP_CALENDAR in the Makefile)."; \
		exit 1; \
	fi
	@echo "Google Calendar in the built app: '$(SHIP_CALENDAR)'."
endef

# Google Chat integration (DEC-116): ON in shipping builds, as OpenPGP.
SHIP_CHAT = YES
SHIP_CHAT_FLAGS = DREAMAIL_CHAT=$(SHIP_CHAT)

define check_chat_switch
	@built=$$(plutil -extract DreaMailChat raw "$(1)/Contents/Info.plist" 2>/dev/null) || { \
		echo "Refusing: the built app has no DreaMailChat key in its Info.plist."; \
		exit 1; \
	}; \
	if [ "$$built" != "$(SHIP_CHAT)" ]; then \
		echo "Refusing: the built app has DreaMailChat='$$built', but builds that"; \
		echo "leave this Mac ship Chat as '$(SHIP_CHAT)' (SHIP_CHAT in the Makefile)."; \
		exit 1; \
	fi
	@echo "Google Chat in the built app: '$(SHIP_CHAT)'."
endef

# The built app must carry exactly the shipped OpenPGP switch value.
define check_pgp_switch
	@built=$$(plutil -extract DreaMailPGP raw "$(1)/Contents/Info.plist" 2>/dev/null) || { \
		echo "Refusing: the built app has no DreaMailPGP key in its Info.plist."; \
		exit 1; \
	}; \
	if [ "$$built" != "$(SHIP_PGP)" ]; then \
		echo "Refusing: the built app has DreaMailPGP='$$built', but builds that"; \
		echo "leave this Mac ship OpenPGP as '$(SHIP_PGP)' (SHIP_PGP in the Makefile)."; \
		exit 1; \
	fi
	@echo "OpenPGP in the built app: '$(SHIP_PGP)'."
endef

# A release is only useful to the installs that read its repository: the
# built app's update channel must name the repository gh publishes to.
# Set it once in Config/Local.xcconfig (docs/RELEASING.md).
define check_update_channel
	@repo=$$(gh repo view --json nameWithOwner -q .nameWithOwner) || { \
		echo "Refusing release: gh cannot tell which repository it publishes to."; \
		exit 1; \
	}; \
	built=$$(plutil -extract DreaMailUpdateChannel raw "$(1)/Contents/Info.plist" 2>/dev/null); \
	if [ -z "$$repo" ] || [ "$$built" != "$$repo" ]; then \
		echo "Refusing release: the built app's update channel is '$$built', but this"; \
		echo "release goes to '$$repo'. Installed copies would never see it. Set"; \
		echo "  DREAMAIL_UPDATE_CHANNEL = $$repo"; \
		echo "in Config/Local.xcconfig."; \
		exit 1; \
	fi
	@echo "Update channel in the built app matches the release repository."
endef

# The signing certificate's name is embedded in every public release zip, and
# an Apple Development certificate is often named after the Apple ID's e-mail
# address. The owner accepted that (DEC-160); a release still refuses unless
# it is accepted on the command line. The name itself is never printed.
define check_signer_address
	@for b in "$(1)" "$(1)/Contents/Library/DreaMailRelauncher.app"; do \
		if codesign -dvv "$$b" 2>&1 | grep '^Authority=' | grep -q '@'; then \
			if [ "$(ACCEPT_SIGNER_ADDRESS)" != "1" ]; then \
				echo "Refusing release: the signing certificate's name contains an e-mail"; \
				echo "address, which every downloaded zip would show. Sign with a certificate"; \
				echo "whose name has none, or accept it: make release ACCEPT_SIGNER_ADDRESS=1"; \
				exit 1; \
			fi; \
			echo "The signing certificate's name contains an e-mail address (accepted)."; \
			break; \
		fi; \
	done
endef

define check_ship_app
	@codesign --verify --deep --strict "$(1)" || { \
		echo "Refusing release: the built app's code signature does not verify."; \
		exit 1; \
	}
	@built=$$(plutil -extract CFBundleShortVersionString raw "$(1)/Contents/Info.plist" 2>/dev/null); \
	if [ "$$built" != "$(VERSION)" ]; then \
		echo "Refusing release: the built app is version '$$built' but the tag would be v$(VERSION)."; \
		echo "The updater rejects a zip whose bundle version differs from its tag."; \
		exit 1; \
	fi
	@team=$$(codesign -dvv "$(1)" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $$2; exit}'); \
	if [ -z "$(TEAM)" ] || [ "$$team" != "$(TEAM)" ]; then \
		echo "Refusing release: the built app is signed by team '$$team', expected '$(TEAM)'."; \
		echo "Existing installs only accept an update from their own Team ID."; \
		exit 1; \
	fi
	@echo "Built app verifies: signature valid, version $(VERSION), team $(TEAM)."
endef

# The installer image people download: DreaMail.app next to an Applications
# link, compressed and read-only. $(1) is the app, $(2) the image to write.
# The image itself is not signed (no Developer ID yet, #406); the app inside
# keeps its own signature, which ditto preserves.
define make_dmg
	rm -rf "$(2).stage"
	mkdir -p "$(2).stage"
	ditto "$(1)" "$(2).stage/DreaMail.app"
	ln -s /Applications "$(2).stage/Applications"
	hdiutil create -quiet -ov -volname DreaMail -srcfolder "$(2).stage" -format ULFO "$(2)" || { \
		rm -rf "$(2).stage"; exit 1; }
	rm -rf "$(2).stage"
	hdiutil verify -quiet "$(2)"
	@echo "Packed $(2)."
endef

# Re-export the AppIcon PNGs when Design/AppIcon.svg changed (no-op otherwise).
icon:
	@scripts/gen-icon.sh

gen: icon
	@scripts/refresh-module-cache.sh $(DD)
	@# Worktrees lack the git-ignored Config/Local.xcconfig (personal signing
	@# identity), so their Debug builds fall back to ad-hoc signing — and every
	@# ad-hoc rebuild is a "new app" to the Keychain, which re-prompts for the
	@# stored OAuth tokens. Link the main checkout's copy in when one exists.
	@main_root=$$(dirname "$$(git rev-parse --path-format=absolute --git-common-dir)"); \
	if [ ! -e Config/Local.xcconfig ] && [ -f "$$main_root/Config/Local.xcconfig" ]; then \
		ln -s "$$main_root/Config/Local.xcconfig" Config/Local.xcconfig; \
		echo "Linked Config/Local.xcconfig from $$main_root (stable signing identity)"; \
	fi
	@# --use-cache: skip rewriting the .xcodeproj when project.yml is unchanged.
	@# An unconditional rewrite dirties the project file and forces xcodebuild
	@# into a full rebuild on every make invocation.
	xcodegen generate --use-cache

# CI builds with WARNINGS_AS_ERRORS=1: a compiler warning in DreaMail's own
# targets fails the build (project.yml routes it to
# SWIFT/GCC_TREAT_WARNINGS_AS_ERRORS; Swift packages are not affected).
# `build`, `test` and `ui-test` take it, and so does whatever runs them (run,
# demo, the pre-commit hook, release's `test` prerequisite) when it is set.
# CI's UI job sets it too: its restored build cache was built with it. The Release
# builds of install and release never take it. Note that `make release`
# waits for a full CI run (`make ui-test-ci`), and that run fails on any
# warning, e.g. a new deprecation after an Xcode update on the runner.
WARNING_FLAGS = $(if $(filter 1,$(WARNINGS_AS_ERRORS)),DREAMAIL_WARNINGS_AS_ERRORS=YES)

test: gen
	# No -quiet: show "Executed N tests" (silent pass looked like a no-op).
	xcodebuild test -project $(PROJECT) -scheme DreaMailTests \
		-destination '$(DESTINATION)' -derivedDataPath $(DD) $(WARNING_FLAGS)

# The whole CI workflow, UI smoke tests included, green on GitHub for the
# pushed HEAD. A pull request, push or manual run that already passed there
# with every UI shard counts (a push to main runs the whole CI, so
# `make release` usually starts nothing); otherwise a manual run starts and
# this waits for it. It cancels a run in progress on the same branch (never
# on main). The branch must be pushed. Requires the gh CLI.
ui-test-ci:
	@ref=$$(git rev-parse --abbrev-ref HEAD); sha=$$(git rev-parse HEAD); \
	echo "CI with the UI smoke tests on $$ref ($$sha)..."; \
	.github/scripts/run-ci.sh --reuse "$$ref" "$$sha" > /dev/null

# Small end-to-end pass over the fictional inbox. No Google account or network
# is involved; this catches launch, navigation, compose, and Settings regressions.
#
# CI-ONLY locally: XCUITest cannot run headless on macOS — it launches the app,
# takes focus, and injects keyboard/mouse events into the live desktop, so a
# local run hijacks the machine for its duration. GitHub Actions runs it,
# with the unit tests and the build, on every pull request, push to main,
# release and manual run, in two parallel jobs on a restored build cache
# (about 20 minutes of tests); `make release` starts a run on main and waits
# (`make ui-test-ci`). Locally the gate is `make test`. To run the UI suite here
# anyway (and surrender the desktop while it runs):
# UI_TEST_LOCAL=1 make ui-test
#
# CI runs the suite in parallel shards, one job each: UI_SHARD=K of
# UI_SHARDS=N (the workflow's matrix sets both). .github/scripts/ui-shards.py
# splits the test classes by measured duration (.github/ui-test-durations.txt);
# a new class gets a shard with no list to edit, and the last shard runs
# every class the others do not, so none falls out of all of them.
# `python3 .github/scripts/ui-shards.py show 3` prints the split.
# CI passes WARNINGS_AS_ERRORS=1 as for `build`, so the UI job reuses the
# unit-test job's DerivedData cache instead of recompiling the app.
# The app under test is io.github.bateman.DreaMail.uitest (UI_TEST_BUNDLE_ID
# above), never the daily Debug app; locally it builds into $(UI_DD).
# No UI_SHARD: the whole suite, but for the Calendar classes (one shard of one).
# UI_CALENDAR=1: the Calendar job instead. The build has DREAMAIL_CALENDAR=YES
# (on this command line only: Config/Signing.xcconfig, install and release
# keep the tracked value) and runs the classes that need it
# (Tests/DreaMailUITests/CalendarSwitch/) with SplitDividerUITests;
# `python3 .github/scripts/ui-shards.py calendar` prints them. No shard runs
# them: they would fail with the switch off.
# The Calendar job turns DREAMAIL_AI_FEATURES=YES on too: Ask AI's Calendar
# tool (DEC-171) needs both switches, as this Mac's Local.xcconfig has them.
# UI_CHAT=1: the Chat job, the same way: DREAMAIL_CHAT=YES on this command
# line and the classes in Tests/DreaMailUITests/ChatSwitch/
# (`python3 .github/scripts/ui-shards.py chat`).
# The Chat job also turns DREAMAIL_AI_FEATURES=YES on and runs the classes
# in Tests/DreaMailUITests/AISwitch/: one macOS job for both switches. The
# UI-test build answers every AI request with its fake model (DemoLLM),
# never the network.
# UI_ONLY="Class[/testMethod] ...": only those tests, for a quick local
# check of a fix; with UI_CHAT=1 or UI_CALENDAR=1 the app keeps that switch
# on. CI never sets it.
# UI_RESULT_BUNDLE=<path> (CI sets it) writes the .xcresult there, a path
# that must not exist yet, instead of under DerivedData's Logs/Test.
# A hung test fails alone after UI_TEST_ALLOWANCE seconds, with a spindump
# in the result bundle, and the run goes on to the next test: twice the
# slowest test on CI (about 90 s, December 2026), in whole minutes.
UI_TEST_ALLOWANCE ?= 180

ui-test: gen
	@if [ "$$CI" != "true" ] && [ "$(UI_TEST_LOCAL)" != "1" ]; then \
		echo "ui-test is CI-only: XCUITest takes over the desktop while it runs."; \
		echo "Run it on GitHub with: make ui-test-ci. To run locally anyway: UI_TEST_LOCAL=1 make ui-test"; \
		exit 1; \
	fi
	@scripts/refresh-module-cache.sh $(UI_DD)
	# XCUITest cannot attach deterministically when another UI-test build with
	# the same bundle id is already open (for example from a different
	# worktree). Only the UI-test build: the daily Debug app stays open.
	-pkill -f "$(UI_APP)/" 2>/dev/null || true
	# The UI-test app persists window frames / prefs between runs; the smoke
	# test asserts default-launch geometry, so start clean. Its own domain
	# only: never the Debug (.debug) or Release app's.
	-defaults delete $(UI_TEST_BUNDLE_ID) 2>/dev/null || true
	# UI_SHARDS has no default: a shard number without its count fails here
	# instead of guessing one.
	flags=""; \
	if [ -n "$(UI_ONLY)" ]; then \
		for t in $(UI_ONLY); do flags="$$flags -only-testing:DreaMailUITests/$$t"; done; \
	elif [ "$(UI_CALENDAR)" = "1" ]; then \
		flags=$$(python3 .github/scripts/ui-shards.py calendar) || exit 1; \
	elif [ "$(UI_CHAT)" = "1" ]; then \
		flags=$$(python3 .github/scripts/ui-shards.py chat) || exit 1; \
	elif [ -n "$(UI_SHARD)" ]; then \
		flags=$$(python3 .github/scripts/ui-shards.py flags "$(UI_SHARD)" "$(UI_SHARDS)") || exit 1; \
	else \
		flags=$$(python3 .github/scripts/ui-shards.py flags 1 1) || exit 1; \
	fi; \
	set -x; \
	xcodebuild test -project $(PROJECT) -scheme DreaMailUITests \
		-destination '$(DESTINATION)' -derivedDataPath $(UI_DD) $(WARNING_FLAGS) $$flags \
		-test-timeouts-enabled YES -maximum-test-execution-time-allowance $(UI_TEST_ALLOWANCE) \
		$(UI_PACKAGE_FLAGS) DREAMAIL_DEBUG_BUNDLE_ID=$(UI_TEST_BUNDLE_ID) $(UI_TEST_SIGN_FLAGS) \
		$(if $(filter 1,$(UI_CALENDAR)),DREAMAIL_CALENDAR=YES) \
		$(if $(filter 1,$(UI_CHAT)),DREAMAIL_CHAT=YES) \
		$(if $(filter 1,$(UI_CHAT)),DREAMAIL_AI_FEATURES=YES) \
		$(if $(filter 1,$(UI_CALENDAR)),DREAMAIL_AI_FEATURES=YES) \
		$(if $(UI_RESULT_BUNDLE),-resultBundlePath '$(UI_RESULT_BUNDLE)')

# The throwaway test app (Debug identity, isolated data).
build: gen
	xcodebuild build -project $(PROJECT) -scheme DreaMail -configuration Debug \
		-destination '$(DESTINATION)' -derivedDataPath $(DD) -quiet $(DEBUG_SIGN_FLAGS) \
		$(WARNING_FLAGS) $(BUILD_ID_FLAGS)

# Build the test app and launch it in place — the "let me look at my change"
# verb. Launches the real-account Debug app by default (isolated data, needs a
# stable signing identity: `make signing-doctor`). `make run DEMO=1` (or
# `make demo`) launches the fictional demo inbox instead (see DemoSeed.swift),
# for screenshots and for debugging without real mail.
DEMO ?= 0
# Perf harness console logs: PERF=1 make run
# (signposts always emit; Console.app subsystem io.github.bateman.DreaMail.perf)
PERF ?= 0
# Check signing before the build so a refusal doesn't cost a full compile.
require-run-signing:
	@if [ "$(DEMO)" != "1" ] && [ "$(VALID_SIGNING_IDENTITY)" != "yes" ]; then \
		echo "Refusing to launch a real inbox with an ad-hoc signature."; \
		echo "Ad-hoc rebuilds repeatedly ask for Keychain access."; \
		echo "Set up signing: run 'make signing-doctor' (free Personal Team)."; \
		echo "Or launch the fictional demo inbox without signing: make run DEMO=1"; \
		exit 1; \
	fi

run: require-run-signing build
	-pkill -f "$(DEBUG_APP)/" 2>/dev/null || true
	open -n "$(DEBUG_APP)" --env DREAMAIL_DEMO=$(DEMO) --env DREAMAIL_PERF=$(PERF)

# Explicit alias for the screenshot/demo verb.
demo: build
	-pkill -f "$(DEBUG_APP)/" 2>/dev/null || true
	open -n "$(DEBUG_APP)" --env DREAMAIL_DEMO=1

# Build Release and install it as your real /Applications app — the "ship it to
# my machine" verb. Replaces whatever DreaMail.app is there. Never silently
# install ad-hoc: doing so changes DreaMail's identity on the next rebuild and
# causes recurring Keychain prompts.
# Local-install speedups, deliberately NOT applied to `make release`:
# ONLY_ACTIVE_ARCH skips the x86_64 slice this Mac never runs, and
# incremental compilation recompiles only changed files (whole-module
# was one ~70s SwiftCompile after any edit). Optimization stays -O.
INSTALL_SPEED_FLAGS = ONLY_ACTIVE_ARCH=YES SWIFT_COMPILATION_MODE=incremental

install: gen require-stable-signing
	xcodebuild build -project $(PROJECT) -scheme DreaMail -configuration Release \
		-destination '$(DESTINATION)' -derivedDataPath $(DD) -quiet \
		$(INSTALL_SPEED_FLAGS) $(INSTALL_SIGN_FLAGS) $(BUILD_ID_FLAGS) $(SHIP_AI_FLAGS) $(SHIP_PGP_FLAGS) $(SHIP_CALENDAR_FLAGS) $(SHIP_CHAT_FLAGS)
	$(call check_relauncher,$(RELEASE_APP))
	$(call check_ai_switch,$(RELEASE_APP))
	$(call check_pgp_switch,$(RELEASE_APP))
	$(call check_calendar_switch,$(RELEASE_APP))
	$(call check_chat_switch,$(RELEASE_APP))
	@echo "Update channel in the built app: '$$(plutil -extract DreaMailUpdateChannel raw "$(RELEASE_APP)/Contents/Info.plist" 2>/dev/null)' (empty: no automatic updates)."
	rm -rf /Applications/DreaMail.app
	ditto "$(RELEASE_APP)" /Applications/DreaMail.app
	@echo "Installed DreaMail.app → /Applications (your daily driver)."

# Benchmarks on the demo mailbox with a Release build (docs/performance.md).
# Launches the app: run one at a time, with the display awake.
BENCH_RUNS ?= 5
bench-build: gen
	xcodebuild build -project $(PROJECT) -scheme DreaMail -configuration Release \
		-destination '$(DESTINATION)' -derivedDataPath $(DD) -quiet \
		$(INSTALL_SPEED_FLAGS) $(INSTALL_SIGN_FLAGS) $(BUILD_ID_FLAGS)

bench-startup: bench-build
	python3 scripts/bench-memory-startup.py startup --runs $(BENCH_RUNS) --app "$(RELEASE_APP)"

bench-memory: bench-build
	python3 scripts/bench-memory-startup.py memory --runs $(BENCH_RUNS) --app "$(RELEASE_APP)"

signing-doctor:
	@if [ "$(VALID_SIGNING_IDENTITY)" = "yes" ]; then \
		echo "Ready: team $(TEAM) has a valid local code-signing identity."; \
	else \
		echo "DreaMail needs stable signing before it can use a real inbox."; \
		echo ""; \
		echo "No paid Apple Developer membership is required:"; \
		echo "  1. Xcode → Settings → Apple Accounts → Add Apple Account"; \
		echo "  2. Select your free Personal Team → Manage Certificates"; \
		echo "  3. Click + → Apple Development"; \
		echo "  4. Put that Team ID in Config/Local.xcconfig (see README)"; \
		echo ""; \
		echo "The fictional demo remains available with: make run DEMO=1"; \
		exit 1; \
	fi

require-stable-signing:
	@if [ "$(VALID_SIGNING_IDENTITY)" != "yes" ]; then \
		echo "Refusing an ad-hoc DreaMail install: it would repeatedly ask for Keychain access after rebuilds."; \
		echo "Run 'make signing-doctor' for the free Personal Team setup."; \
		exit 1; \
	fi

# `gh release create` tags whatever the REMOTE's main points at, not local
# HEAD. Cutting a release with the version bump still unpushed therefore
# publishes a correct zip under a tag whose source carries the *old* version,
# and anyone building from that tag gets the previous release (this happened
# on v0.4.1; see docs/RELEASING.md). Requiring HEAD to be exactly origin/main
# catches every shape of it at once — unpushed, behind, diverged, or released
# off a side branch — and the clean-tree check covers changes that would land
# in the zip but not the tag. Runs before `test` so it fails in a second
# rather than after the suite.
require-pushed:
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "Refusing release: the working tree isn't clean."; \
		echo "Uncommitted changes would ship inside the zip but not in the tagged source."; \
		git status --short; \
		exit 1; \
	fi
	@git fetch --quiet origin main || { \
		echo "Refusing release: couldn't fetch origin/main to check where the tag would land."; \
		exit 1; \
	}
	@head_sha=$$(git rev-parse HEAD); remote_sha=$$(git rev-parse FETCH_HEAD); \
	if [ "$$head_sha" != "$$remote_sha" ]; then \
		echo "Refusing release: HEAD is not what origin/main points at, so the tag"; \
		echo "would land on the wrong commit."; \
		echo "  HEAD         $$(git rev-parse --short HEAD)  $$(git log -1 --format=%s HEAD)"; \
		echo "  origin/main  $$(git rev-parse --short FETCH_HEAD)  $$(git log -1 --format=%s FETCH_HEAD)"; \
		echo ""; \
		echo "Push main (or check it out) and try again."; \
		exit 1; \
	fi

# Build Release, zip the app bundle, pack the DMG, write SHA256SUMS (both),
# and publish a GitHub release tagged v<MARKETING_VERSION>. People install
# from the DMG; the in-app updater downloads only the zip and verifies it
# against SHA256SUMS, then the app's code signature / Team ID / notarization.
# Bump MARKETING_VERSION in project.yml first; requires the gh CLI.
# Two signing tiers (see docs/RELEASING.md "Signing tiers"):
#   - Developer ID identity present  -> Manual Developer ID signing + notarize.
#   - Otherwise, free Personal Team  -> Apple Development signing, no
#     notarization. Existing installs on the same Team ID update fine (this is
#     how every release to date has shipped); other people's Macs get
#     Gatekeeper warnings and should build from source.
# Both tiers use Distribution entitlements (full library validation).
release: require-pushed test ui-test-ci
	@if [ -z "$(TEAM)" ] || [ "$(VALID_SIGNING_IDENTITY)" != "yes" ]; then \
		echo "Refusing release: no valid signing identity for DEVELOPMENT_TEAM in Config/Local.xcconfig."; \
		echo "Run 'make signing-doctor' for the free Personal Team setup."; \
		exit 1; \
	fi
	@if [ "$(VALID_DEVELOPER_IDENTITY)" = "yes" ]; then \
		echo "Release signing team $(TEAM) with Developer ID (will notarize)."; \
	else \
		echo "Release signing team $(TEAM) with Apple Development (free Personal Team, no notarization)."; \
		echo "Existing installs on team $(TEAM) update fine; strangers' Macs will see Gatekeeper warnings."; \
	fi
	@# The shipped binary gets the CI guarantee: GRDB pinned by commit, and
	@# downloaded afresh so SwiftPM verifies its checksum (docs/DEPENDENCIES.md).
	python3 .github/scripts/check-package-pins.py
	rm -rf $(SHIP_DD)/SourcePackages
	@if [ "$(VALID_DEVELOPER_IDENTITY)" = "yes" ]; then \
		xcodebuild build -project $(PROJECT) -scheme DreaMail -configuration Release \
			-destination '$(DESTINATION)' -derivedDataPath $(SHIP_DD) -quiet \
			CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=$(TEAM) \
			DREAMAIL_APP_ENTITLEMENTS=Sources/DreaMail/DreaMail.Distribution.entitlements $(BUILD_ID_FLAGS) $(SHIP_AI_FLAGS) $(SHIP_PGP_FLAGS) $(SHIP_CALENDAR_FLAGS) $(SHIP_CHAT_FLAGS); \
	else \
		xcodebuild build -project $(PROJECT) -scheme DreaMail -configuration Release \
			-destination '$(DESTINATION)' -derivedDataPath $(SHIP_DD) -quiet \
			DREAMAIL_APP_ENTITLEMENTS=Sources/DreaMail/DreaMail.Distribution.entitlements $(BUILD_ID_FLAGS) $(SHIP_AI_FLAGS) $(SHIP_PGP_FLAGS) $(SHIP_CALENDAR_FLAGS) $(SHIP_CHAT_FLAGS); \
	fi
	# Notarize and staple (Developer ID builds only): the in-app updater and
	# Gatekeeper both reject un-notarized Developer ID builds. One-time setup:
	#   xcrun notarytool store-credentials $(NOTARY_PROFILE) \
	#     --apple-id <appleid> --team-id $(TEAM) --password <app-specific-pw>
	@if [ "$(VALID_DEVELOPER_IDENTITY)" = "yes" ]; then \
		cd $(SHIP_DIR) && \
		ditto -c -k --keepParent DreaMail.app notarize-upload.zip && \
		xcrun notarytool submit notarize-upload.zip \
			--keychain-profile $(NOTARY_PROFILE) --wait && \
		rm notarize-upload.zip && \
		xcrun stapler staple DreaMail.app; \
	fi
	$(call check_relauncher,$(SHIP_APP))
	$(call check_ai_switch,$(SHIP_APP))
	$(call check_pgp_switch,$(SHIP_APP))
	$(call check_calendar_switch,$(SHIP_APP))
	$(call check_chat_switch,$(SHIP_APP))
	$(call check_update_channel,$(SHIP_APP))
	$(call check_signer_address,$(SHIP_APP))
	$(call check_ship_app,$(SHIP_APP))
	cd $(SHIP_DIR) && \
		ditto -c -k --keepParent DreaMail.app $(ZIP_NAME)
	$(call make_dmg,$(SHIP_APP),$(SHIP_DIR)/$(DMG_NAME))
	cd $(SHIP_DIR) && \
		shasum -a 256 $(ZIP_NAME) $(DMG_NAME) > SHA256SUMS && \
		echo "Checksum:" && cat SHA256SUMS
	gh release create v$(VERSION) \
		$(SHIP_DIR)/$(ZIP_NAME) \
		$(SHIP_DIR)/$(DMG_NAME) \
		$(SHIP_DIR)/SHA256SUMS \
		--title "DreaMail $(VERSION)" --generate-notes
	@echo "Released v$(VERSION) with SHA256SUMS — installed Release apps on this channel will offer it within a day."
	@$(MAKE) --no-print-directory tap-bump || echo "Tap bump failed; the release is out. Fix it and run make tap-bump."

# Commit Casks/dreamail.rb for the published v$(VERSION) into a local clone
# of the Homebrew tap (DEC-212). The DMG's sha256 comes from the release's
# own SHA256SUMS, downloaded, so a standalone run matches what was uploaded.
# Pre-releases and drafts are skipped. It never pushes: it prints the push.
TAP_DIR = build/homebrew-tap
TAP_REPO = https://github.com/dreamail-app/homebrew-tap.git
tap-bump:
	@state=$$(gh release view v$(VERSION) --json isDraft,isPrerelease \
		--jq 'if .isDraft or .isPrerelease then "skip" else "ok" end') || { \
		echo "Refusing tap bump: no release v$(VERSION) on GitHub."; exit 1; }; \
	if [ "$$state" = skip ]; then echo "Skipping tap bump: v$(VERSION) is a draft or a pre-release."; exit 0; fi; \
	tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	gh release download v$(VERSION) -p SHA256SUMS -D "$$tmp" && \
	if [ -d $(TAP_DIR)/.git ]; then git -C $(TAP_DIR) pull -q --ff-only origin main; \
	else git clone -q $(TAP_REPO) $(TAP_DIR); fi && \
	python3 scripts/tap_bump.py $(VERSION) "$$tmp/SHA256SUMS" $(TAP_DIR)

# Check the DMG packaging locally, without releasing: `make build` first.
DMG_APP ?= $(DEBUG_APP)
dmg:
	@test -d "$(DMG_APP)" || { echo "No app at $(DMG_APP): run make build first."; exit 1; }
	$(call make_dmg,$(DMG_APP),build/$(DMG_NAME))

# Reclaim all build output — the local ./build tree plus any stray per-project
# DerivedData caches Xcode may have left in ~/Library.
clean:
	rm -rf build
	rm -rf ~/Library/Developer/Xcode/DerivedData/DreaMail-*
	@echo "Cleaned ./build and ~/Library DerivedData/DreaMail-* caches."

# The checks CI runs on Linux (the "Workflow hardening" job). Need python3
# and shellcheck (`brew install shellcheck`), not Xcode.
checks: script-tests shellcheck docs-check
	python3 .github/scripts/check-workflows.py
	python3 .github/scripts/check-package-pins.py

# What the macOS CI round would otherwise find 30 minutes later: a test using
# a type its target does not compile, and the source rules that unit tests
# check by reading the sources (each rule names the test it mirrors). Also
# runs docs-check, check-workflows.py and check-shared-docs.py. CI runs it in
# the "Shared docs" job.
.PHONY: precheck
precheck:
	python3 scripts/precheck.py

# Pull requests write their plan rows, C-nn checks, changelog entry and
# DEC/version rows to docs/pending/<branch-with-dashes>.md, never to the
# shared documents (docs/pending/README.md). `docs-collect` folds every
# fragment in and deletes it, on a `docs/collect-...` branch; `docs-check`
# only validates them (format, ids unique), as CI does.
docs-collect:
	python3 scripts/collect_docs.py

docs-check:
	python3 scripts/collect_docs.py --check

# Regenerate the reaction emoji picker's list (DEC-139) from Unicode's
# emoji-test.txt, downloaded by hand from
# https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt
emoji-catalog:
	@test -n "$(EMOJI_TEST)" || { echo "usage: make emoji-catalog EMOJI_TEST=path/to/emoji-test.txt"; exit 1; }
	python3 scripts/gen_emoji_catalog.py "$(EMOJI_TEST)"

# Unit tests of the Python scripts: the CI guards in .github/scripts and the
# MCP helpers in scripts/. The helpers run with HOME in the git-ignored build
# tree, as ScriptEndpointTests.swift gives them a throwaway one, so no real
# MCP token or config can be picked up.
SCRIPT_TESTS_HOME = build/script-tests-home
script-tests:
	python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v
	mkdir -p $(SCRIPT_TESTS_HOME)
	HOME="$(CURDIR)/$(SCRIPT_TESTS_HOME)" python3 -m unittest discover -s scripts/tests -p 'test_*.py' -v

# Every tracked *.sh file (every shell script in the repository ends in .sh;
# a new one must too). The names go NUL-separated from git to shellcheck and
# are never expanded by a shell. A finding judged a false positive gets a
# `# shellcheck disable=SCxxxx` with its reason on that line, never a global
# exclude.
shellcheck:
	@command -v shellcheck >/dev/null || { echo "shellcheck not found: brew install shellcheck"; exit 1; }
	@shellcheck --version | sed -n 2p
	@[ -n "$$(git ls-files '*.sh')" ] || { echo "No shell scripts found."; exit 1; }
	git ls-files -z '*.sh' | xargs -0 shellcheck

# Install the git hooks (run once per clone).
#   pre-commit   runs the unit tests.
#   post-merge   removes the branches that `git merge` just merged, and any
#                branch already merged into main, with their worktrees.
#                Git does not run it for a merge that stopped on a conflict;
#                run `make prune` after those.
# Hooks live in the common git dir, so linked worktrees share them.
HOOKS_DIR = $(shell git rev-parse --git-common-dir)/hooks
hooks:
	printf '#!/bin/sh\nexec make -C "$$(git rev-parse --show-toplevel)" test\n' > $(HOOKS_DIR)/pre-commit
	cp scripts/post-merge-hook.sh $(HOOKS_DIR)/post-merge
	rm -f $(HOOKS_DIR)/post-commit
	chmod +x $(HOOKS_DIR)/pre-commit $(HOOKS_DIR)/post-merge
	@echo "hooks installed: pre-commit (tests; skip with --no-verify), post-merge (prune merged branches)"

# Remove local branches and worktrees already merged into main.
prune:
	scripts/prune-merged.sh
