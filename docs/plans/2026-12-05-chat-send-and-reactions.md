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
