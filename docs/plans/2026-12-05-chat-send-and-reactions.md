# Chat: sending messages and reactions (parked)

Status: planned on 5 December 2026 at the owner's request and parked for later. No session started. Builds on Chat PRs 1–3 (connect, shell, read-only data; see `docs/chat-analysis.md`).

Both PRs are Standard tier (sending, network, OAuth scopes): ponytail-review full and the security audit in parallel; they go to CI together in one train.

**Owner's prerequisite:** add the new scopes in the Google Cloud console and consent again. Before starting, check in Google's documentation the exact scope names (expected `chat.messages.create` and a reactions scope) and whether Google classes them as sensitive (app verification).

**Out of scope** (each one is a PR of its own, if asked): text formatting ("A"), GIFs and stickers, "+" and file upload, voice messages, scheduled send (first check that the API allows it), editing or deleting one's own messages, @mention completion, real-time updates. Their icons are not shown until the feature exists.

## PR A: sending (`feature/chat-send`)

- Compose field at the bottom of the conversation, with Google Chat's look: a pill-shaped field; placeholder "History is on" / "History is off" from the space's setting; an emoji button (opens the macOS character picker); a send arrow on the right.
- Return sends, Shift+Return adds a line; in a thread the message is a reply in that thread.
- The sent message shows at once; if sending fails it stays, marked as not sent, with a way to retry.
- Hover bar on a message: "Reply" (quotes the message) and ⋮ with only the items that need nothing new (e.g. "Copy text"). Identify the hourglass-like icon in the owner's screenshot before deciding whether to include it.
- UI tests on what is visible (field, Return sends, Shift+Return adds a line, the message appears), keepAlways screenshots. Nothing logs message content.

## PR B: reactions (`feature/chat-reactions`, on top of PR A)

- Under each message, reactions grouped with their count; on hover, who reacted.
- Hover bar: three quick reactions (the most used emoji) and the smiley with "+" that opens the picker. Clicking one's own reaction removes it.
- UI tests on the hover bar and the reactions shown, keepAlways screenshots.

## Other parked work (owner's list, 5 December 2026)

Each item is a separate PR, to be scoped with the owner before it starts.

- **Chat: link previews and images.** Messages show link previews (image, title, site) and inline images, as Google Chat does.
- **Chat: senders' profile photos.** Each message group shows the sender's avatar, as Google Chat does.
- **Contacts.** Address completion should offer every address Gmail collects, including "Other contacts" (Gmail's auto-saved addresses; likely the People API with `contacts.other.readonly`, to be checked). A Contacts view opens from an icon in the rail, next to Settings and Chat.
- **AI through an API.** Smart compose and autocomplete as Gmail's paid tier offers ("Help me write", in-line suggestions), backed by a model API; first tested with an Anthropic API key. Check first what the app already has: `docs/plans/2026-08-12-ask-mish-byom-design.md` and the existing AI features.
- **Group scheduling polls (Calendly Meeting Polls).** A "Poll times" button in the compose window opens Calendly's meeting-poll page inside DreaMail, signed in with the owner's Calendly account. The owner creates the poll there, and DreaMail inserts the poll's link into the draft. Checked on 5 December 2026: Calendly has no API to create or read meeting polls; Doodle's API is enterprise-only; Cal.com's API has no polls; a self-hosted Rallly is ruled out because the owner's server is not online all the time. First step: check that Calendly lets its poll page open inside another app (an embedded web view) and how to read the link it produces; if it does not, the idea is dropped. One-to-one times stay as Gmail does them ("Offer times", from the calendar DreaMail already reads).
