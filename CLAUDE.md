# Project instructions

## Communication style: concise

This applies to every conversation in a session: replies to the owner, reports
to the orchestrator, and messages between sessions.

- Lead with the result or the decision needed. No preamble, no recap of the request.
- Say only what the reader needs to act: what changed, what is verified, what is
  not, what is blocked. Leave out the story of how you got there.
- Short sentences, plain words. A few bullets at most; a table only for
  enumerable facts.
- One status line while working, not a running commentary.
- Ask a question only when it blocks the work, and ask it once.
- Details (logs, long lists, design notes) go in the PR body, not in chat.
- Never trade accuracy for brevity: failures, skipped steps and unverified
  claims are always stated.

The owner writes in Italian: answer the owner in Italian. Code, commits, PR
texts and repository documents follow the language already used in each file.

## Process: review tiers

The orchestrator picks one tier per task, from the owner's request. When in
doubt between two tiers, it uses the stricter one and says which it chose.

| Tier | When | Model | Reviews | CI and merge |
|---|---|---|---|---|
| Simple | A trivial change: one property, a colour, a size, a label. | Sonnet | None. | Merged straight into `main`, without waiting for CI. |
| Low risk | Not complex and with a low security risk (no auth, network, storage, deletion, logging, CI or dependency changes). | Sonnet | `ponytail-review` in `full` mode only; no security audit. | Regular pull request, merged on green CI. |
| Standard | Everything else. | Opus, medium effort | `ponytail-review` in `full` mode and the security audit, in parallel. | Regular pull request, merged on green CI. |

- `ponytail-review` runs in `full` mode, no longer `ultra`.
- A Simple change is still checked after the merge: the next push run on
  `main` that finishes must be green (a later push cancels an earlier run),
  and a red run is fixed at once.

## Process: shared documents through fragments

A pull request never edits `CHANGELOG.md`, `docs/piano-sviluppo.md` or
`docs/registro-decisioni.md`: each merge would put every other open pull
request in conflict. It writes its plan row, manual checks (C-nnn),
changelog entry, decisions (DEC-nnn) and register version row to its own
file, `docs/pending/<branch with "/" as "-">.md`, in the format of
`docs/pending/README.md`. CI rejects a direct edit of the shared documents
and an edit of another branch's fragment. The orchestrator folds the
fragments in with `make docs-collect` on a `docs/collect-<date>` branch,
the only one allowed to edit the shared documents; that pull request
changes only docs, so CI skips the macOS jobs. `make docs-check` validates
the fragments and the uniqueness of C-ids, DECs and versions.

The release collect pull request (the docs plus the `MARKETING_VERSION`
bump in `project.yml`) does not wait for its own CI: CI counts `project.yml`
as code and would run every macOS job on code the trains already verified.
The orchestrator cancels that run at once and squash-merges. Only the push
run on `main` that follows gates `make release`, which reuses it.
`make release` runs in a clean checkout at `origin/main`; in a fresh
worktree run `make build` first, or PGPBundleTests fails ("No built
DreaMail app").

## Process: CI trains

Reviewed changes share one CI run, so the macOS runners do not saturate.
CI runs on every pull request, drafts included, and not on branch pushes:
a session therefore does not open its pull request. Simple changes stay out
of trains, and so do branches allowed to edit the shared documents
(`docs/collect-…`, `deps/dreamail-openpgp-v…`): on a train those edits fail
"Shared docs".

- A session pushes its branch once its tier's reviews are done and sends
  the orchestrator the branch, its head and the pull request text. It
  pushes only as `git push [-u] origin <branch>`, with nothing after the
  branch name (e.g. `git push -u origin fix/xyz`): a hook approves that
  form alone, and any other form asks for permission again.
- Before every push a session runs `make precheck` and pushes only when it
  exits 0. It catches on Linux, in seconds, what a macOS round would find
  30 minutes later: a test using a type its target does not compile, and
  the source rules some unit tests enforce (`scripts/precheck.py`).
- When "Unit tests & build" fails, CI cancels the rest of the run: that
  job's failures are enough for the round. The rule "all failures at once"
  applies to the UI jobs.
- When at least 2 branches wait, the orchestrator builds `ci/train-N` from
  `origin/main` by merging their heads, without rebasing, in the order it
  chooses: CI and test fixes first, and a branch built on another branch of
  the train after that branch. With a single branch waiting, it opens
  that pull request alone instead.
- Before the push it runs `make docs-check` on the train, and
  `.github/scripts/check-shared-docs.py origin/main <branch>` on each
  branch (on the train every fragment is accepted). On a duplicate id, the
  session of the most recent branch renumbers its own.
- It opens a draft pull request "Train: <branches>" into `main`, never
  merged, and stops pushes from the sessions involved.
- Green train: the orchestrator opens each pull request at the head the
  train carried, cancels its CI at once (the train verified that head) and
  squash-merges them in train order. Then the train is closed; closing it
  deletes its branch (`delete-closed-train.yml`). A push to `main` cancels
  the push run before it, and each run compares with the last green push
  run, so only the run of the last merge finishes and it judges them all.
  It must be green.
- Red train: the culprit (the branch whose files or tests the failure
  involves) leaves the train, its session fixes it, and `ci/train-N+1` is
  built without it. One re-run per job, as always. On `main`, CI is run
  again as a manual run, never as a re-run of an old push run: that would
  cancel the push run of the newest commit.
- CI recognises a train by its branch name: "Shared docs" accepts every
  fragment on it, and still rejects edits of the shared documents.
- Before opening any pull request, the orchestrator checks whether another pull request's CI is running. If one is, it opens nothing alone: it cancels that run and builds a train with both branches. A run on
  `main` counts too: GitHub starts a push run after every push to `main`
  (a merge, a force push). The orchestrator waits for it, or cancels it
  when a pull request already passed with the same tree, before opening a
  pull request: two runs at once compete for the macOS runners.
- Changes to documents only (plans, analyses, decisions) collect on one branch and reach `main` once, not one pull request each: every merge to `main` starts a CI run.
- When more branches are expected within about half an hour, the orchestrator waits and puts them in the same train.

## Process: local orchestrator on the owner's Mac

- The orchestration can move to a Claude Code session on the owner's Mac,
  only when the owner starts it (typically at night). The cloud
  orchestrator never asks to attach a computer, never asks for repository
  trust and never messages sessions on the Mac.
- The handoff goes through a file, not through messages between sessions:
  the orchestrator handing over writes the state (open pull requests and
  branches with their heads, trains, sessions, pending manual checks, rules
  in force) and the owner passes it on; the way back works the same.
- Only one orchestrator at a time: whoever handed over does not push, merge
  or start sessions until the file comes back.
- On the Mac the parallel work runs as sub-agents in separate git
  worktrees. Before every push: `make test`, the UI tests touched by the
  change, `make checks` and `make precheck`; push only with everything
  green locally. Then the same trains, tiers, reviews and CI on GitHub.
- Locally a UI test runs alone: `UI_TEST_LOCAL=1 make ui-test
  UI_ONLY="Class[/testMethod]"`, never the whole suite (CI runs the rest),
  and never two UI runs at once: XCUITest takes over the desktop. This Mac's
  `Config/Local.xcconfig` turns AI and Calendar on, while CI's smoke jobs
  build with them off: to reproduce CI, pass the switches through
  `UI_TEST_SIGN_FLAGS` (e.g. `... DREAMAIL_AI_FEATURES= DREAMAIL_CALENDAR=`).
  A UI test never skips on purpose: CI rejects skips not listed in
  `.github/test-skip-allowlist.txt`.
- An agent drives and screenshots only the demo app it launched, by PID,
  and captures only that window, never the full screen: the owner's real
  DreaMail may be open.
- Screenshots and checks only with the demo inbox, never with the owner's
  real accounts.

## Product default: do as Gmail does

When a request leaves a choice open and an assumption is needed (behaviour,
defaults, wording, placement, what a setting applies to), take what Gmail
does, on the web first, as the assumption. State the assumption in the same
message that starts the work, and do not stop to ask.

Decisions already recorded in `docs/registro-decisioni.md` come first: where
one of them differs from Gmail on purpose (for example generic notifications
by default, or "deleted means gone"), it stands.

## Commits: no personal e-mail addresses

The owner keeps his e-mail addresses private on GitHub and has push
protection on for commits that expose them. A commit made in a session uses
the session's own author identity; no commit, trailer, file or pull request
text carries one of the owner's personal addresses. Where the owner must be
named as author, use `bateman@users.noreply.github.com`.
