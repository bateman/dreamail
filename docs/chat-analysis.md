# Analysis: Google Chat in the client

Status: analysis, 2 December 2026, approved the same day. The owner's
own decisions: Chat is for **personal Gmail accounts only**, as Gmail web offers it
to them, and notifications follow Gmail's "Allow chat notifications"
(section 13). The owner's quick check of 6.4 succeeded the same day:
`spaces.list` answers a personal account, at least through Google's own
client. All decisions of section 20 (DEC-116 to DEC-121) were approved
by the owner on 2 December 2026, recorded in `docs/registro-decisioni.md`.
No app
code changes with this document.

Legend used throughout:

- **[V]** verified: in the code of this repository (file named), or in an
  official Google page (URL named), read on 2 December 2026;
- **[A]** assumed: Gmail or Google Chat behaviour from memory, not found in
  an official page today, or a consequence inferred and not tested;
- **[P]** proposal of this document.

Example addresses and names: `example.com` only. Abbreviations for URLs:
`DG` = https://developers.google.com/workspace/chat, `REF` =
`DG/api/reference/rest/v1`.

## 1. Summary

1. **Personal accounts only, and that is the blocking question.**
   - **Owner's decision:** Chat in DreaMail is for personal @gmail.com
     accounts. Workspace accounts are out of scope. The owner does not use
     them, and supporting them would add admin controls and policy errors
     to design and test.
   - **[V] Google's prerequisite:** every Chat API guide lists "A Business
     or Enterprise Google Workspace account with access to Google Chat" as
     a prerequisite. `DG/troubleshoot-chat-apps` says "To build a Chat app
     or use the Chat API, you must use a Google Workspace account." The
     same page says "Google Chat users can use Chat apps without a Google
     Workspace account".
   - **[A] No official page says whether a personal @gmail.com user can
     call the Chat API through a client in a personal Cloud project.**
   - **If C-129 shows it cannot, the feature is not built,** and that is
     recorded (DEC-116). There is no fallback to Workspace.
   - **Two checks before any UI.** First a quick check without code
     (6.4). **Done on 2 December 2026, positive:** `spaces.list` returned
     200 with the account's DMs, group chats and spaces, through Google's
     own client. Still open, for PR 1 and C-129:
     - DreaMail's own client and project;
     - the configured Chat app (send, read state);
     - reading messages.
2. **[V] Sending and marking read need a "configured Chat app".**
   Read-only calls with user authentication need only the API enabled and
   an OAuth client. Create and update calls (`spaces.messages.create`,
   `updateSpaceReadState`) also need the Chat API's configuration page
   filled in (name, avatar, description) (`DG/configure-chat-api`). The
   owner does this once, in the project that holds DreaMail's OAuth client
   (section 6.3). [A] Whether a personal Cloud project can fill in that
   page is part of the blocking question.
3. **[V] Reading messages always needs a *restricted* scope**
   (`chat.messages.readonly`). That is the same class as the existing
   `gmail.modify`, so the project's verification status does not change:
   Testing mode, test users, 7-day refresh tokens. A public release would
   need restricted-scope verification, as Gmail already does (section 6).
4. **[P] Scopes for v1, the narrowest that work:** `chat.spaces.readonly`,
   `chat.messages.readonly`, `chat.messages.create`,
   `chat.memberships.readonly`, `chat.users.readstate`, plus
   `userinfo.email` for the account check. `chat.messages` was not asked
   for in v1; since DEC-154 it is, for editing and deleting the user's
   own messages (Google names no narrower scope for `messages.patch` and
   `messages.delete` with user authentication). The grant is
   separate, per account, like Calendar's (`CalendarAuthorization`,
   DEC-042). The Gmail sign-in gets no new scope.
5. **[V] No push without a server.** Real-time events come through the
   Workspace Events API to a Pub/Sub topic in a billing-enabled project.
   Each user would need IAM rights on a subscription in that project.
   **[P] DreaMail polls** (section 9). The quotas are per project and per
   space, not per user, and far above what polling uses.
6. **[V] No unread count in the API.** There is only
   `SpaceReadState.lastReadTime`. A space is unread when its newest message
   from someone else is later than that time. **[P]** A dot per
   conversation and, on the rail button, a count of unread DMs and
   @mentions, or a dot for other unread space activity (10.1). Opening a conversation marks it read after the mail
   pane's 1 s dwell.
7. **Notifications as Gmail (owner's decision).** A per-account "Allow
   chat notifications", on by default. When on, chat notifications are
   mail notifications: the same system and the same generic rule
   (DEC-014, DEC-056), with macOS Focus respected. When off, only the
   indicator on the Chat button remains (section 13).
8. **[P] Privacy as DEC-113.** Chat content never reaches AI, MCP, mail
   search, logs or notification text. The cache lives
   in the encrypted database, bounded (30 days, 200 messages per
   conversation, 24 h for spaces with history off), and is deleted with
   the account or the Chat connection (DEC-019).
9. **[P] Behind `DREAMAIL_CHAT`**, off until complete, built like
   `DREAMAIL_CALENDAR`. Six PRs, each testable in CI with a fake transport.

## 2. State of the code [V]

### 2.1 What Chat reuses

| File | What it does today | What Chat reuses |
|---|---|---|
| `Calendar/CalendarFeatures.swift` | Build switch `DREAMAIL_CALENDAR` (Info.plist `DreaMailCalendar`), empty in `Config/Signing.xcconfig:47`. Off: transport, authorization and token source refuse before any I/O | The pattern, copied as `ChatFeatures` (`DREAMAIL_CHAT`, `DreaMailChat`) |
| `Calendar/CalendarAuthorization.swift` | Separate consent per account: its own refresh token (`calendarRefreshToken.<account>`, Keychain), `userinfo.email` to check the grant belongs to the account, `CalendarGrant` reading the scopes actually granted (the user can untick some) | The pattern: `ChatAuthorization`, `ChatGrant`, `chatRefreshToken.<account>` |
| `Calendar/CalendarClient.swift` | Transport, token source, errors classified without response bodies, 403/429 rate limits honoured | Transport and error mapping, copied for Chat endpoints |
| `Calendar/CalendarIntegration.swift` | The only door for the UI. Per-account rate-limit pause, a per-account `generation` counter (bumped on disconnect, checked before every write back), logs nothing | Same shape: `ChatIntegration` |
| `Calendar/CalendarPanelSync.swift`, `CalendarPanelStore.swift`, `CalendarPanelDemo.swift` | Polling, cache tables cascading from `account`, demo through a fake transport on an in-memory database | Same structure |
| `UI/AccountRail.swift` | The strip left of the sidebar: account avatars, "+", and at the bottom the Settings gear. The comment on `bottomArea` already plans "a later link (contacts, chat, calendar) goes in the stack above it" | The Chat button goes there |
| `Support/NotificationContent.swift`, `Support/Notifier.swift` | Generic text unless the account's "Show sender and subject in notifications" is on (DEC-014, DEC-056). Identifiers name the account as a salted hash, so removing an account withdraws its notifications. Dock badge | Same rules for Chat notifications. The Dock badge stays mail-only (DEC-120) |
| `Support/PlainTextLinks.swift`, `Support/ExternalLinkRecovery.swift` | Only `http`, `https`, `mailto` become links. In plain text a link's visible text is always its destination | Link rules for chat text (section 11) |
| `Support/MarkReadOnOpen.swift` | Mark-read after a 1 s dwell on the opened thread; leaving cancels | The same policy for a conversation |
| `Support/PollCadence.swift` | 60 s when frontmost, 180 s in the background, 300 s in Low Power Mode | The background and Low Power values |
| `Support/DiagnosticLog.swift` | Redacted by construction: endpoints parameterised, no bodies, accounts as hashes | Chat errors go through it as status and reason token only |
| `Support/AccountPhoto.swift` | The account's own photo, downscaled, stored in the encrypted DB | Pattern if avatars come later (20.8) |
| `Tests/.../RemoteImageFetchTests.swift` | Scans a folder for forbidden logging calls | The same scan over `Chat/` and the Chat views |

Migrations: `origin/main` registers up to `v82` (`Store/Database.swift`).
Chat's tables take the next free number when PR 3 is written.

### 2.2 Gmail scopes

`OAuthConfig.scopes` (`Auth/OAuth.swift`): `gmail.modify`,
`gmail.settings.basic`, `userinfo.email`, `userinfo.profile`. Chat adds
nothing there.

## 3. Owner's requests, and their limits [P]

| Request | Proposal | Limit or remark |
|---|---|---|
| Personal Gmail accounts only (owner's decision, 2 December) | "Connect Google Chat" is offered only for accounts whose address is `@gmail.com` or `@googlemail.com`. In a Gmail client every personal account has such an address; a Workspace account has its own domain [A] | Workspace accounts: no Chat button content, no consent, no admin handling. The rail button hides when no personal account exists [P] |
| Entry point: a button in the sidebar, above Settings | The account rail's bottom area, directly above the gear (2.1). Section 10.1 | The gear sits in the account rail, the strip left of the sidebar. "Sidebar" is read as that strip |
| Chat in the main area: list in the middle column, conversation in the reading pane | Replaced by the owner on 3 December 2026: a Chat panel docked like the compose card, the mail columns untouched (10.2) | Gmail web's chat panel, list then conversation with Back |
| v1: list DMs and spaces, read, send text, unread markers and badge | Yes (sections 9–13) | Group chats (`GROUP_CHAT`) count as DMs, as Gmail lists them [A] |
| Deferred items | Section 19, each with its reason | |
| Per-account consent like Calendar | Yes. The pattern is DEC-042's separate consent (`CalendarAuthorization`). DEC-112 is "no new scope", which Chat cannot follow: it is all new scopes, on a new grant | |
| Owner adds the scopes to the consent screen | Exact list in 6.3 | Plus enabling the API and the Chat configuration page (6.3) |
| Privacy like DEC-113, generic notifications | Section 14 | |
| Encrypted cache, deleted with the account | Section 9.3 | |
| Feature flag `DREAMAIL_CHAT` | Section 8.1 | |

## 4. Gmail and Google Chat reference

| Fact | Tag and source |
|---|---|
| Personal Google accounts can use Chat: "To use Chat, you need a Google Account." Chat is in Gmail or at chat.google.com | [V] https://support.google.com/chat/answer/7653601 |
| Chat in Gmail is turned on in Settings → Chat and Meet. "If you use a work or school account, your organization determines if this option is available." | [V] https://support.google.com/chat/answer/9341104 |
| "Find all your spaces and messages in Home", with an all/unread toggle. Shortcuts Home, Mentions, Starred. "Sections" for spaces and apps; Direct messages is its own list | [V] https://support.google.com/chat/answer/14170781 |
| Conversations listed "with the newest at the top" | [A] seen only as a search snippet of https://support.google.com/chat/answer/7652236 |
| Mark as read / Mark as unread from a conversation's More options; an unread conversation has "a dot … next to it in your conversation list"; an "Unread" line in the conversation; Home's "Unread" filter | [V] https://support.google.com/chat/answer/9965883 |
| Unread rows in bold; number badge on Gmail's Chat icon; separate mentions badge | [A] not in the pages read |
| Notification levels: "All", "For you" (@mentions and followed threads), "None" (only an indicator for @mentions) | [V] https://support.google.com/chat/answer/7655718 |
| Gmail on the computer: Settings → See all settings → Chat and Meet → Manage chat settings → under "Desktop notifications", "Allow chat notifications". "By default, you receive notifications when: Someone @ mentions you / Someone reacts or responds to your message." Per space: "All", "Main conversations", "For you", "None"; per DM: "All", "None" (group DMs also "Only @mentions"). "If you mute a specific conversation or set your Chat status to 'Do not disturb,' you won't receive notifications." | [V] https://support.google.com/mail/answer/7655718 |
| Default of "Allow chat notifications" | [A] the page does not state it; on, per the owner |
| Keys: Enter "Send reply"; Shift+Enter "Insert new line in message"; Ctrl/⌘+S focus the reply box; ↑ edit the previous message; Shift+↑/↓ "previous or next unread space or direct message"; `/` search; `q` or Ctrl/⌘+Shift+K new chat | [V] https://support.google.com/chat/answer/7649271 |
| History: "save your conversation or have it automatically deleted after 24 hours"; personal users choose, work users as their organization allows | [V] https://support.google.com/chat/answer/7664687 |

## 5. Chat API facts [V]

### 5.1 Method by method

Sources: each method's page under `REF`. User authentication only. No
method page has a "Workspace only" or consumer-account note; the
prerequisite in §1, item 1, comes from the guides.

| Method | Use in v1 | User-auth scopes accepted | Notes |
|---|---|---|---|
| `spaces.list` | Conversation list | `chat.spaces.readonly`, `chat.spaces` | `pageSize` default 100, max 1000. `filter` on `spaceType`. "Group chats and DMs aren't listed until the first message is sent." |
| `spaces.get` | Refresh one conversation | same | |
| `spaces.findDirectMessage` | Not in v1 (new conversations deferred) | same | 404 when no DM exists |
| `spaces.messages.list` | Read | `chat.messages.readonly`, `chat.messages` | `pageSize` default 25, max 1000. `filter` on `createTime` (`>`, `<`, `AND`) and `thread.name`. `orderBy` `createTime` ASC (default) or DESC. `showDeleted`: deleted messages keep their delete time, "message content is unavailable" |
| `spaces.messages.get` | Not needed | same | |
| `spaces.messages.create` | Send | `chat.messages.create`, `chat.messages` | "The content of message can only contain text" with user auth. Max 32,000 bytes. `messageId` must start with `client-` (≤ 63 characters, lowercase). `requestId` makes the call idempotent. Creates a new thread unless `messageReplyOption` says otherwise. Needs the configured Chat app (§1, item 2) |
| `spaces.members.list` | DM and group names | `chat.memberships.readonly`, `chat.memberships` | |
| `users.spaces.getSpaceReadState` | Unread | `chat.users.readstate.readonly`, `chat.users.readstate` | Only `name` and `lastReadTime` |
| `users.spaces.updateSpaceReadState` | Mark read / unread | `chat.users.readstate` only | `updateMask=lastReadTime`. A time later than the newest message "is coerced to match the latest message create time". Thread replies "rely on the thread read state" |
| `users.spaces.threads.getThreadReadState` | Not in v1 (threads deferred) | readstate scopes | |

`updateSpaceReadState` is an update call, so it also needs the configured
Chat app [V `DG/configure-chat-api`: "To perform create, update, and delete
API calls … you must also configure the Chat API"]. Without it there is no
mark-read either.

### 5.2 Resources

- **Space** (`REF/spaces`): `spaceType` ∈ `SPACE`, `GROUP_CHAT` ("3 or
  more people"), `DIRECT_MESSAGE` (two humans, or a human and a Chat app;
  `singleUserBotDm` for the latter). `displayName` "For direct messages,
  this field might be empty". `lastActiveTime` "Timestamp of the last
  message in the space". `spaceHistoryState` ∈ `HISTORY_OFF` ("Messages
  and threads are kept for 24 hours"), `HISTORY_ON`.
  `externalUserAllowed` mentions callers with "a consumer account
  (unmanaged user account)". `membershipCount.joinedDirectHumanUserCount`
  counts human members. On a personal account (6.4) DMs come without
  `displayName`, and DMs never used have `lastActiveTime` at the Unix epoch
  [V owner's check].
- **Message** (`REF/spaces.messages`): `text` ("Plain-text body"),
  `formattedText` (output only, with `<users/{user}>` and
  `<{url}|{rendered_text}>` markup), `argumentText`, `annotations`
  (`USER_MENTION`, `SLASH_COMMAND`, `RICH_LINK`, `CUSTOM_EMOJI`),
  `cardsV2`, `attachment`, `thread`, `threadReply`,
  `quotedMessageMetadata`, `deletionMetadata`, `emojiReactionSummaries`,
  `clientAssignedMessageId`, `privateMessageViewer`, `lastUpdateTime`.
  `sender` with user auth: `name` and `type` only, except for space members
  and people with "prior affinity".
- **User** (`REF/User`): `name` (`users/{id}`), `displayName`,
  `avatarUrl`, `email`, `type`, `isAnonymous`. With user auth the
  reference page says only `name` and `type` are populated, unless the
  person is a space member or has affinity with the caller. The guide
  `DG/identify-reference-users` says "The API populates `displayName`,
  `email`, and `avatarUrl`" for internal and external users, so
  "developers don't need to call the Directory API to resolve names".
  `users/123` is "the same person as `people/123` in the People API".
  Anonymous users: `displayName` omitted.

### 5.3 Formatting

Source: `DG/format-messages`. Two syntaxes, chosen by the message's
`markupSyntax`:

- `MARKUP_SYNTAX_CHAT`: `*bold*`, `_italic_`, `~strike~`, `` `mono` ``,
  a code block in three backticks, "Asterisk or hyphen followed by a space"
  for bullets, `<https://example.com|text>`, `<users/{user}>`;
- `MARKUP_SYNTAX_MARKDOWN`: `**bold**`, `*italic*`, `~~strike~~`,
  `[text](url)`.

Cards: with user auth only "as part of the Developer Preview Program"
(`REF/spaces.messages`). Others' messages may still carry cards from Chat
apps.

### 5.4 Quotas

Source: `DG/limits`.

- **Per project, per minute:** 3,000 each for message reads, message
  writes, space reads, membership reads, read-state reads and read-state
  writes.
- **Per space, per second** (shared by every app): 15 reads, 1 write.
- **Per user:** quotas only for sections, availability and custom emoji,
  none used here.
- "No limit to the number of requests you can make per day."
- **On excess:** "429: Too many requests". Use truncated exponential
  backoff, `min(2^n + random ms, maximum_backoff)`, with a maximum of
  "typically 32 or 64 seconds". Hidden "additional internal limits" exist
  on busy spaces.

## 6. OAuth scopes and consent

### 6.1 Scopes and classes [V]

Source: `DG/authenticate-authorize`, "Chat API scopes". Prefix
`https://www.googleapis.com/auth/`.

| Scope | Google's description | Class | v1 |
|---|---|---|---|
| `chat.spaces.readonly` | "View chat and spaces in Chat." | Sensitive | **Yes** |
| `chat.spaces` | "Create conversations and spaces and see or edit metadata…" | Sensitive | No (new conversations deferred) |
| `chat.messages.readonly` | "View messages and reactions in Chat." | **Restricted** | **Yes** |
| `chat.messages` | "View, compose, send, update, and delete messages…" | **Restricted** | **Yes** since DEC-154: edit and delete the user's own messages only |
| `chat.messages.create` | "Compose and send messages in Chat." | Sensitive | **Yes** |
| `chat.memberships.readonly` | "View members in Chat conversations." | Sensitive | **Yes** |
| `chat.users.readstate.readonly` | "View last read time for Chat conversations." | Sensitive | No: the read-write scope covers reading |
| `chat.users.readstate` | "View and modify last read time…" | Sensitive | **Yes** (marking read) |

Plus `userinfo.email` (non-sensitive, already in the Gmail sign-in) to
check that the grant is for the account it is attached to, as Calendar
does.

`chat.memberships.readonly`: DMs come without `displayName` on a personal
account [V owner's check, 6.4], so a DM's name comes from its members. A
DM with no messages has no sender to take a name from, so the scope is
very likely needed. C-129 confirms it; only if message senders and
`spaces.list` give every name is it dropped before PR 3.

### 6.2 What the classes mean for DreaMail's project [V]

- **Testing mode** (https://support.google.com/cloud/answer/15549945):
  "limited to up to 100 test users"; "Authorizations by a test user will
  expire seven days from the time of consent". The same 7-day rule is in
  https://developers.google.com/identity/protocols/oauth2. DreaMail
  already lives with this because of `gmail.modify` (restricted). Chat
  adds a second weekly re-consent per account, unless both grants are
  given on the same day [A].
- **Restricted scopes in production**
  (https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification):
  "Apps accessing restricted data from or through a third-party server
  must undergo an annual security assessment". There are exceptions for
  "personal use" and for development and testing. DreaMail has no server,
  so the assessment clause should not apply [A]. Verification itself would
  still be needed for a public release, as it already is for Gmail.
- **Incremental authorization is not supported for installed apps**
  (https://developers.google.com/identity/protocols/oauth2/native-app).
  Every scope is asked for in one consent. A later scope (for example
  `chat.messages` for edit) means a full second consent. This is one
  reason to settle the v1 list now.

### 6.3 What the owner sets up in the Google Cloud project [P]

In the project that holds DreaMail's OAuth client:

1. **Enable the Google Chat API** (APIs & Services → Library).
2. **Data access (consent screen) → Add scopes**:
   `https://www.googleapis.com/auth/chat.spaces.readonly`,
   `https://www.googleapis.com/auth/chat.messages.readonly`,
   `https://www.googleapis.com/auth/chat.messages.create`,
   `https://www.googleapis.com/auth/chat.memberships.readonly`,
   `https://www.googleapis.com/auth/chat.users.readstate`,
   `https://www.googleapis.com/auth/chat.messages.reactions` (DEC-141),
   `https://www.googleapis.com/auth/chat.messages` (DEC-154).
3. **Google Chat API → Configuration**: app name, avatar URL and
   description, needed for `messages.create` and `updateSpaceReadState` (§1, item 2). Interactive features
   off [A: allowed for a user-auth-only client; not stated on the page
   read]. Visibility limited to the owner's own accounts where the page
   offers it.
4. **Test users**: every account that connects Chat, as today for Gmail.

Per §1, item 1, steps 1–3 may need the project to belong to a Workspace
organization, or be done from a Workspace account [A]. If the owner's
personal project cannot do them, the feature is not built (DEC-116).

### 6.4 Quick check before PR 1, without code [P]

The owner can test the API with a personal account in a few minutes:

1. Open the method page
   https://developers.google.com/workspace/chat/api/reference/rest/v1/spaces/list
   and its "Try it!" panel (the APIs Explorer).
2. Leave the request empty, tick Google OAuth 2.0 with the scope
   `chat.spaces.readonly`, click Execute, and sign in with the personal
   @gmail.com account.
3. Read the result:
   - a list of spaces (or an empty list) means that the Chat API answers
     a personal account;
   - a 403 or 400 saying the account or the app is not allowed means it
     probably does not.
4. Optionally repeat with `spaces.messages.list` (scope
   `chat.messages.readonly`) on one of the listed spaces.

Limits of this check. It must not be read as more than it is:

- **The panel runs on Google's own project and OAuth client, not on
  DreaMail's** [A: the panel's contents were not in the page text read,
  but the APIs Explorer is Google's client]. A success does not show that
  DreaMail's personal, unverified project may call the API: Google may
  require a Workspace-owned project, or a configured Chat app, that its
  own project has.
- **Only read calls are tested.** `messages.create` and
  `updateSpaceReadState` need the configured Chat app (§1, item 2), which
  the panel cannot test.
- **A failure is stronger evidence than a success:** if Google's own
  client is refused for a personal account, DreaMail's will be too [A].

So: failure → stop here and record it (DEC-116). Success → go on to PR 1
and C-129, which test DreaMail's own project.

**Result, 2 December 2026: positive.** The owner ran `spaces.list` from
the "Try it!" panel with a personal @gmail.com account: **200**, with the
account's DMs, group chats and named spaces. Reading the space list works
for a personal account, at least with Google's client. Structural facts
from the response (no names or content recorded):

- `spaceType` takes all three values: `DIRECT_MESSAGE`, `GROUP_CHAT`,
  `SPACE`;
- DMs have no `displayName`: their name must come from the members
  (10.3), so `chat.memberships.readonly` is very likely needed;
- some DMs are with Chat apps (`singleUserBotDm: true`);
- some DMs have `lastActiveTime` at the Unix epoch (1970-01-01): no
  messages;
- `membershipCount.joinedDirectHumanUserCount` is present;
- `spaceHistoryState` is `HISTORY_ON` on the spaces seen;
- the whole list fit in one page on this account. `nextPageToken` is
  still handled (9.3).

Still to verify with PR 1 and C-129:

- DreaMail's own client and personal project;
- the configured Chat app, for sending and read state;
- `spaces.messages.list`.

## 7. Workspace accounts and admin controls: out of scope

Excluded by the owner's decision (§1, item 1). A Workspace admin can block
third-party apps or Chat's high-risk scopes (`chat.messages.readonly`
included) [V https://support.google.com/a/answer/7281227], so supporting
Workspace would mean designing and testing for policy errors the owner
cannot reproduce. DreaMail does not offer Chat on Workspace accounts at
all (section 3).

**[P] Grant states for personal accounts.**

- A grant that needs reconnecting (401, `invalid_grant`, the 7-day Testing
  expiry) keeps its cache read-only for at most 7 days, then wipes it.
- A 403 that is not a rate limit (Google refused the account or the app):
  polling stops for the account, the cache is wiped (DEC-019), and the
  list says "Google Chat isn't available for this account" with the
  reason token in the details. No retry loop.
- A partial grant (scopes unticked at consent) is read as in
  `CalendarGrant`:
  - without `chat.messages.readonly` there is no Chat;
  - without `chat.messages.create` the compose box says "Sending isn't
    allowed for this account" and stays disabled;
  - without `chat.users.readstate` unread dots are computed, but nothing
    is marked read on Google.

## 8. Architecture [P]

Folder `Sources/DreaMail/Chat/`, mirroring `Calendar/`.

### 8.1 Switch

`ChatFeatures` (`DREAMAIL_CHAT`, Info.plist `DreaMailChat`), empty in
`Config/Signing.xcconfig`. With the switch off:

- no rail button, no menu item, no shortcut;
- `ChatTransport.live` refuses before sending;
- `ChatAuthorization.request` refuses before a listener or browser opens;
- `ChatTokenSource` refuses before the Keychain is read.

CI's UI-test job passes `DREAMAIL_CHAT=YES` on the `xcodebuild` line, as it
does for Calendar.

### 8.2 Client

`ChatClient`: `spaces(pageToken)`, `space(id)`, `members(space)`,
`messages(space, after:, pageSize:, order:, showDeleted:)`,
`readState(space)`, `markRead(space, at:)`, `send(space, text, messageId)`.

- `fields=` lists limited to what is stored.
- Errors as `CalendarError`: status and Google's reason token, never the
  body.
- Retry-After honoured.

### 8.3 Store and migration

Tables, all cascading from `account`, deleted by `ChatStore.forget`:

- `chatGrant`;
- `chatSpace`;
- `chatMember`;
- `chatMessage`.

Contents and retention are in 9.3. One migration in PR 3, with the next
free number.

**As built in PR 3 (migration v84):** the tables are `googleChatAccount`
(the grant's row: the user's own `users/{id}`, last poll, when the grant
was lost), `googleChatSpace`, `googleChatMember` and `googleChatMessage`.
`chatMessage` and `chatConversation` were already Ask AI's tables. Each
cascades from the one before it, the first from `account`, so a
disconnect deletes one row and removing the account deletes the rest.
The granted scopes are not stored: each token refresh names them.

### 8.4 Sync

`ChatSync` holds the polling of section 9. Every network result is
written only if the account's `generation` is unchanged since the request
started: disconnect, account removal and a refused grant all bump it, as
in `CalendarIntegration`. So a poll in flight when the user disconnects
writes nothing back.

### 8.5 Integration

`ChatIntegration` is the only door for the UI: connect, disconnect, list,
open, send, mark read and unread, unread count. It also holds the
per-account rate-limit pause. It logs nothing.

### 8.6 Views

`ChatPanelView` (the card, 10.2) holding `ChatListView` and
`ChatConversationView` with its compose box, `ChatRailButton`,
`ChatAccountSettings` (Settings → Accounts). `ChatShell` holds the panel's
state; `ChatPanelLayout` its geometry; `ChatPanelKeys` its key routing.

### 8.7 Demo

`ChatDemo`: a fake `ChatTransport` serving fictional conversations
(`example.com` people), on an in-memory database through the real
integration, under `DREAMAIL_DEMO=1`. Never the network. Section 17.

## 9. Sync and cache [P]

### 9.1 Polling, not events

Why not the Workspace Events API
(https://developers.google.com/workspace/events, `/guides/events-chat`,
`/guides/create-subscription`) [V]:

- delivery is Pub/Sub only, from a "Google Cloud project with billing
  enabled";
- Chat's service account must be given Publisher on the topic;
- subscriptions with resource data last "Up to 4 hours", without it up to
  7 days, and must be renewed;
- pulling needs `pubsub.subscriptions.consume`
  (https://docs.cloud.google.com/pubsub/docs/access-control), so each user
  would need IAM on the owner's project, or credentials shipped in the
  app.

None of that fits a local-first client with no server. Whether Chat events
are GA, and whether personal accounts can subscribe, is [A]: not needed
once polling is chosen.

### 9.2 Cadence

Per account with Chat connected:

| State | What is polled | Every |
|---|---|---|
| Chat panel open, app frontmost, window visible | The open conversation: `messages.list`, newest 50 (new messages, edits, reactions, deletions), no read state (DEC-152) | 3 s (10 s in Low Power) |
| same | `spaces.list` (all pages), then read state and new messages for spaces whose `lastActiveTime` moved | 30 s |
| App frontmost, Chat not on screen | `spaces.list` and changed spaces | 60 s (`PollCadence.active`) |
| App in background | same | 180 s (`PollCadence.background`) |
| Low Power Mode | same | 300 s |
| Offline, grant unusable, rate-limit pause | nothing | — |

- Each interval varies by ±25 %, as Calendar does.
- Opening Chat, waking the Mac and the app becoming active each poll at
  once.
- **Cost, Chat on screen:** about 20 + 2 + 4k requests a minute per
  account (DEC-152; 6 + 6 + 2 + 4k before), with k = spaces changed per poll (read state and messages, two
  polls a minute). That is far below 3,000 per
  project per minute for a few users, and below 15 reads per second per
  space. With 100 test users (the Testing cap) all on screen at once it is
  about 2,500 a minute [A: worst case].
- **429, `RESOURCE_EXHAUSTED`, or 403 with a rate-limit reason:** the
  account's pause, truncated exponential backoff from 2 s up to 64 s with
  jitter, Retry-After if larger but capped at 15 minutes. The quota is per
  project, so a 429 can hit every account at once: the first-launch
  read-state sweep runs at most 4 requests at a time.
- **5xx and timeouts:** skip this round. Two in a row start the same
  backoff.

### 9.3 What is cached, and for how long

| Table | Content | Kept |
|---|---|---|
| `chatGrant` | Scopes granted, state (usable, refused, needs reconnect) | Until disconnect |
| `chatSpace` | id, `spaceType`, `displayName` (or the DM's other member), `lastActiveTime`, `lastReadTime`, `spaceHistoryState`, `singleUserBotDm`, newest message id seen, last successful poll | While listed by `spaces.list`. Gone when absent from a **complete** listing (last page without `nextPageToken`); a listing cut by an error deletes nothing |
| `chatMember` | Per space: user id, display name, type (human or app), whether it is the user. Avatar URL **not** stored in v1 (20.8) | With its space |
| `chatMessage` | id, space, sender id, `createTime`, `lastUpdateTime`, `text` (capped at 32,000 bytes, the API's own maximum), annotations needed for rendering (mentions, link ranges), flags: has cards, has attachment (name only), is thread reply, quoted, deleted | The newest 200 per space and at most 30 days old. In `HISTORY_OFF` spaces, 24 h after `createTime`, as Google |

- **Writes:** a poll merges new messages. Opening a conversation re-reads
  its newest 50 with `showDeleted=true`, ordered DESC, and replaces those
  rows. That brings in edits (`lastUpdateTime`) and deletions of recent
  messages. A deleted message's row is removed, not shown as "deleted":
  "deleted means gone" (DEC-019) [A: Gmail shows "Message deleted"]. Older
  edits and deletions show only when the user scrolls back to them, which
  re-reads that page.
- **Reconciliation:** once a day per space with cached messages, and on
  opening it, the whole cached window (200 messages, one page with
  `pageSize=200`, `showDeleted=true`) is re-read and replaces the rows, so
  a message deleted or edited on Google after it left the newest 50 does
  not stay in the cache for 30 days. Cost: one request per active space per
  day.
- **Purges run without the network:** the 30-day, 200-message and
  `HISTORY_OFF` 24-hour rules run at launch and on a local hourly timer,
  whatever the grant or network state, not only after a poll.
- **Scrolling past the cache:** online, older pages are fetched and kept
  in memory only. Offline, the list ends with "Older messages aren't
  available offline".
- **Deletion:** `secure_delete` and the WAL scrub, as other tables.
  Disconnect and account removal leave nothing: rows, Keychain token, and
  delivered notifications (DEC-019).
- **Never read by:** the search index (`message_fts`), AI context, Ask
  AI, MCP tools, notification text. Never logged.
- **Bounds:** about 200 messages × the number of active spaces × at most
  32 KB. In practice messages are short, a few MB per account [A].

## 10. Views [P]

### 10.1 Entry point

- **Rail button:** a button in `AccountRail.bottomArea`, directly above
  the gear and below the divider.
  - Symbol `bubble.left.and.bubble.right`, same size and colour as the
    gear.
  - Tooltip "Chat (⌥⌘J)", accessibility label "Chat", identifier
    `accountRail.chat`.
  - Its "on" state while Chat is shown: the selected accessibility trait
    only. No ring: the ring belongs to the account avatars; the button is a
    plain glyph with the gear's style, weight, colour and hover (owner's
    decision of 3 December 2026).
- **Badge:** as Gmail [A: Gmail's exact drawing]. For the accounts the
  rail shows (all accounts with Chat connected, or the selected one):
  - a number: unread DMs and group chats, plus spaces with an unread
    @mention of the user. Drawn like the account avatars' unread badge,
    "99+" above 99;
  - a plain dot: other unread space activity, when the number is zero;
  - nothing: when nothing is unread.

  The same with notifications on or off (section 13).
- **Absent** with the switch off, and when DreaMail has no personal
  (`@gmail.com`) account. With the switch on and a personal account not yet
  connected, the button opens Chat with "Connect Google Chat in Settings".
- **Menu and keys:** View → "Chat" (⌥⌘J [A: free in DreaMail, which uses
  ⌥⌘0, E, K, M, S; to check against macOS text views]) opens and closes
  the panel, as the button does.

### 10.2 Layout

Owner's change of 3 December 2026, replacing the "Chat mode" of the first
version of DEC-118: **Chat never replaces the mail columns.** It opens in
a panel docked like the compose card (DEC-105), and reuses its placement
code (`ComposePlacement`: gutters, card height, full-screen height).

- **Mail:** sidebar, list and reading pane stay where they are and stay
  usable while the panel is open; their dividers move as without it
  (C-100).
- **Card:** 360 pt wide, as tall as the compose card (500 pt, less on a
  short window), at the window's bottom-trailing corner. Inside: the
  conversation list (10.3); a click opens the conversation (10.4) with the
  compose box at the bottom and a Back to the list, as Gmail's chat panel.
  Gmail's Chat sections (Home, Direct messages, Spaces, Mentions, Starred)
  are deferred (section 19): v1 has one list.
- **Full screen:** the header's Full screen button (the compose card's
  symbol) widens the panel over the sidebar, the list and the reading pane
  (the account rail stays), list and conversation side by side when both
  fit (320 pt + 420 pt); the same button returns to the card. Closing the
  panel leaves full screen.
- **Beside compose (owner's decision of 3 December 2026, "as Gmail"):**
  the cards line up along the bottom from the right. The compose card
  takes the rightmost place and the Chat card slides to its left, 12 pt
  apart, whatever the compose card's form (floating, minimized, full
  screen, inline, side by side: its width and gutter as `ComposePlacement`
  draws it). Where the Chat card does not fit there, it shrinks to its
  title bar, "Chat" and the unread badge; a click on the bar opens it
  again, minimizing the compose card to make room. The two never overlap,
  and nothing is lost: the open conversation and the text being written
  stay.
- **Close:** the header's ×, the rail button, ⌥⌘J, or Esc with the focus
  in the panel when not typing (in the compose box Esc only leaves the
  box).
- **Calendar and Ask AI** stay available beside the panel; neither reads
  or shows Chat data (owner's decision of 3 December 2026, DEC-121).
- **Unified view** ("All accounts" in the rail): the lists of all
  accounts with Chat connected, merged by `lastActiveTime`. A single
  account shows only its own. [PR 2: the account colour mark on unified
  rows is not drawn yet.]

### 10.3 Conversation list

- **One row per space:**
  - avatar: initials disc for DMs, a space glyph for spaces and group
    chats;
  - name: the space's `displayName`; for a DM, the other member's display
    name; for a group chat without a name, the members' first names joined
    ("Ada, Bo, Cy");
  - one line with the last message: sender's first name and the text,
    plain, one line, no formatting;
  - time of `lastActiveTime`, in the mail list's date format.
- **Order:** newest `lastActiveTime` first [A Gmail]. Spaces whose
  `lastActiveTime` is the Unix epoch have no messages: they go at the
  bottom, without a time or a last-message line (6.4).
- **Unread:**
  - bold name and a dot, as the mail list [A Gmail bold; V dot];
- **App DMs** (`singleUserBotDm: true`) are **not listed** in v1.
  Gmail does not show them among direct messages: installed apps appear
  in a separate "Apps" area of Chat's sidebar ("On the left sidebar, under
  "Apps," open an app" [V https://support.google.com/chat/answer/7655820];
  the "Direct messages" heading lists "DMs between you and others" [V
  https://support.google.com/chat/answer/14170781]). v1 has one list and
  no sections, so they come with the sections (section 19). They are kept
  in `chatSpace` (never shown, never polled for messages), so they do not
  count as unread.
- **Context menu:** Mark as read (Gmail's label [V]). Mark as unread is
  deferred (section 19).
- **Keys:** `j`/`k` and arrows move; Return opens; Shift+↑/↓ next and
  previous unread (Gmail Chat [V]).

### 10.4 Conversation

- **Header:** name, type ("Direct message", "Group chat", "Space"),
  member count for spaces, "History is off" when `HISTORY_OFF` (with "
  Messages are deleted after 24 hours"), and "Open in Google Chat". Its
  URL is never taken from the server: it is built from the space id, only
  if the id matches `^spaces/[A-Za-z0-9_-]+$`, as
  `https://chat.google.com/room/<id>` or `/dm/<id>` [A: Google's web URL
  form], scheme `https`, host exactly `chat.google.com`, no userinfo, no
  port.
- **Messages,** oldest at the top, scrolled to the first unread or the
  bottom:
  - consecutive messages from one sender within 5 minutes share one
    header (name, time) [A Gmail];
  - an "Unread" line above the first unread message, as Gmail [V];
  - own messages show "You" [A: Gmail aligns all messages on one side].
- **Thread replies** (spaces with threads): shown in time order, each with
  a small "Reply in a thread" note linking nothing in v1. Replying in a
  thread is deferred. A message sent from DreaMail starts a new thread,
  which is the API's default [V].
- **Content the client cannot show** gets a one-line placeholder with
  "Open in Google Chat": cards ("Message with a card"), attachments
  ("Attachment: report.pdf"), custom emoji (`:name:`). Quoted messages
  show the quoted text as a plain block.

### 10.5 Compose box

- A multi-line text field at the bottom of the reading pane, "Message
  {name}" as placeholder [A Gmail].
- **Enter sends, Shift+Enter adds a line** [V Gmail Chat]. ⌘S focuses
  the box from the conversation [V Gmail, Ctrl/⌘+S]. Esc leaves the box.
- **Sending:**
  - plain text, `messageId = client-<uuid lowercase>` and the same
    `requestId` on a retry, so a retry after a timeout cannot post twice
    [V idempotency; A: the exact answer to a repeat];
  - the message appears at once in grey "Sending…", and turns normal when
    Google returns it.
- **Text:**
  - Chat's own markup syntax is sent as typed (`*bold*` becomes bold on
    the recipient's side, as in Gmail) [A: `markupSyntax` left unset,
    Chat syntax the default];
  - no formatting toolbar in v1;
  - over 32,000 bytes, Send is disabled and a counter shows
    "Message too long" [V limit].
- **Failure:** the message stays in place, red, "Not sent. Retry ·
  Delete". Retry reuses the same `messageId` and `requestId`; a 409
  `ALREADY_EXISTS` counts as sent. Delete removes the local copy; after a
  timeout (the message may have arrived) it first says "This message may
  already have been sent. Check Google Chat." Offline: Send disabled with
  "You're offline". No outbox queue, as Calendar (DEC-110).
- **Draft:** the box's text is kept per conversation in memory while the
  app runs; it is not stored [P: avoids storing unsent text; Gmail keeps
  drafts A].

## 11. Rendering messages safely [P]

- **Native text only:** SwiftUI `Text` / `AttributedString`. No
  WKWebView, no HTML, no remote images, no link previews.
- **Source:**
  - `text` plus `annotations`, not `formattedText`: annotations give
    ranges and user ids for mentions and rich links. Every annotation's
    `startIndex` and `length` is checked against the text (in the units the
    API documents [A: UTF-16]) and dropped if out of range;
  - Chat markup is parsed by the project's own small, unit-tested parser
    (bold, italic, strike, inline code, code block, bullets): linear time,
    no backtracking regex, nesting capped, with the same bounds as
    `PlainTextLinks` (scan length, link count);
  - **never** `AttributedString(markdown:)` or another system Markdown
    parser: they accept any link scheme and image syntax;
  - a message whose `markupSyntax` is Markdown uses the same parser with
    the Markdown table of 5.3.
- **Links:**
  - only `http`, `https`, `mailto` (the existing rules);
  - `<url|text>` and `[text](url)` show the text followed by the host in
    secondary style ("report (example.com)"), with the full URL in the
    tooltip. This keeps `PlainTextLinks`' rule that a link cannot hide
    where it goes. The host comes from the parsed URL (never from the
    text), without userinfo (`https://a.example.com@b.example.com` shows
    `b.example.com`), IDN hosts in punycode. When the visible text itself
    looks like a URL or a host different from the destination, only the
    destination is shown. The link text is cleaned as below first;
  - schemes as `ExternalLinkRecovery`: anything else stays plain text;
  - a click opens the default browser, as links in mail;
  - Google redirector and `chat.google.com` links are not special.
- **Mentions:** `@` plus the display name from `chatMember`, or "@someone"
  when unknown. Never a raw user id.
- **Untrusted text:** C0 and C1 controls (except newline and tab),
  U+200B–U+200F, U+202A–U+202E, U+2066–U+2069, U+061C and U+FEFF removed,
  as `CalendarInvite.textSafe` does for invitation text. The same cleaning
  applies to display names, space names, mentions, the list's preview line
  and the sender name in notifications.
- **Remote content** follows the existing rules: nothing loads without
  them. Avatars are initials (20.8). Image attachments and rich-link
  previews are not fetched in v1.

## 12. Unread and read state [P]

- **Unread:** a space is unread when its newest cached message **from
  someone else** has `createTime > lastReadTime`. The unread count of a
  space is those messages (capped at "99+").
  - Messages the user sent are ignored. Google may or may not advance the
    read state when the user posts through the API [A]; after a send, the
    client sets `lastReadTime` to the sent message's time.
- **Read state is fetched** on each list poll for spaces whose
  `lastActiveTime` moved **and for spaces unread locally** (reading on the
  web does not move `lastActiveTime`, so without this a dot would never
  clear), and for all spaces on the first poll after launch (one request
  per space, at most 4 at a time; for 200 spaces about 200 requests once,
  well under quota).
- **Marking read:**
  - Opening a conversation, with the reading pane staying on it for 1 s
    (`MarkReadOnOpen`) and the app frontmost, calls
    `updateSpaceReadState` with the newest message's `createTime` [V
    coercion].
  - New messages arriving while the conversation is open and the window
    key are marked read at the next poll.
  - Not marked read while the window is in the background or the
    conversation scrolled away from the bottom [A Gmail].
- **Thread replies:** `SpaceReadState` does not cover them [V]. In v1 a
  thread reply counts as unread like any message by `createTime`. Google
  may show such a space as read when DreaMail shows it unread, or the
  reverse [A]. Manual check C-131 measures it; thread read state comes
  with threaded replies (section 19).
- **Gmail parity:** Gmail and chat.google.com use the same read state, so
  reading on the web clears DreaMail's dot at the next poll and the
  reverse [A: same server state].

## 13. Notifications [P]

As Gmail (owner's decision, 2 December 2026). Source:
https://support.google.com/mail/answer/7655718 (section 4).

- **Setting:** a per-account switch "Allow chat notifications" in
  Settings → Accounts (Gmail's label), **on by default** as in Gmail [A:
  the page does not state the default; the owner's choice].
- **Switch on: chat notifications are mail notifications.**
  - Same path: `Notifier`, `UNUserNotificationCenter`.
  - Same text rule (DEC-014, DEC-056): generic by default, "New chat
    message" (or "N new chat messages"), no sender, no space name, no
    text. The account's existing "Show sender and subject in
    notifications" also applies to chat: with it on, the sender's name
    and the space name appear (the closest thing to a subject). The
    message text never does, as the mail snippet never does. The
    setting's help text says that space names then show on the lock
    screen.
  - No new setting for chat details.
  - Focus and Do Not Disturb: respected, because the notifications are
    ordinary ones (no time-sensitive or critical level) [A: macOS
    behaviour for ordinary notifications].
  - Google Chat's own "Do not disturb" status and per-conversation mute
    are not read in v1 [A: no read API for them in the v1 scopes]. A user
    who mutes a space in Gmail can still be notified by DreaMail.
- **What notifies:**
  - every new message in a DM or group chat;
  - an @mention of the user in a space.

  This is "All" for DMs and Gmail's stated default for spaces ("Someone
  @ mentions you") [V]. "Someone reacts or responds to your message"
  needs reactions and threads, both deferred (section 19).

  Nothing is notified for:
  - the user's own messages;
  - messages already read;
  - messages while that conversation is open and the window key.
- **Switch off: only the indicator remains, as Gmail.**
  - No system notification.
  - The Chat button still shows its badge (10.1): the count of unread DMs
    and group chats plus spaces with an unread @mention.
  - Other unread space activity shows only as a dot on the button, as
    Gmail keeps an indicator for @mentions under "None" [V] [A: Gmail's
    exact drawing].
- **Identifiers:** salted hashes of account and space, as
  `NotificationContent`. Withdrawn when the conversation is read, when the
  message is deleted, when the space returns 404 or leaves `spaces.list`,
  when the switch is turned off, on disconnect and on account removal
  (DEC-019).
- **Background:** notifications in the background rely on the 180 s poll
  with ±25 % jitter: up to about 4 minutes late, 6 in Low Power Mode
  (stated in the setting's help text).
- **Dock badge:** stays mail only (DEC-084: mail counts and badge follow
  the mail list). The Chat count is only on the rail button
  (DEC-120).

## 14. Privacy and security [P]

- **Chat data never reaches:** the AI context, Ask AI, MCP tools, the mail
  search index (`message_fts`), notification text beyond 13, or logs.
  - A unit test scans `Chat/` and the Chat views for logging calls, as
    `RemoteImageFetchTests` does.
  - A behavioural test seeds chat rows, then asserts that MCP tool
    output, the Ask AI context and `message_fts` hold no chat text. The
    chat tables share the database, so a static "no import of `ChatStore`"
    check is not enough.
  - Chat content stays out of Spotlight, `NSUserActivity` (Handoff), state
    restoration and window titles (the window title says "Chat", never a
    conversation name).
  - Changing this needs a new owner decision, as DEC-113.
- **Errors:** status plus Google's reason token only (`DiagnosticLog`).
  Endpoints are parameterised (`/spaces/{id}/messages`). Space ids, user
  ids, names and text never go into a log.
- **Text from others is untrusted:** native rendering only, bounded
  parsing, links with their visible host, `https` only for "Open in
  Google Chat" (section 11).
- **Writes only on an explicit action:** Send, mark read on open, Mark as
  read or unread. No automatic message.
- **Least privilege:** no `chat.spaces` (create). `chat.messages.reactions`
  came with DEC-141; `chat.messages` with DEC-154, used only to edit and
  delete the user's own messages (checked against the cache before any
  request; never `force`, which would delete others' replies). The grant
  is read from the token response, never assumed: without a scope its
  feature is off and reading goes on.
- **Separate refresh token:** in the Keychain (`chatRefreshToken.<account>`).
  Today Calendar's disconnect only deletes its Keychain item; nothing in the
  repository calls Google's revoke endpoint [V `CalendarIntegration`]. So a
  Chat disconnect that only deleted the token would leave the restricted
  grant live at Google. **[P]** Disconnect calls
  `https://oauth2.googleapis.com/revoke` with the Chat refresh token, **if**
  C-129 shows that this does not also kill the Gmail token. Gmail and Chat
  share one OAuth client, so it may [A]. If it does, Disconnect deletes the
  token only, and Settings says "DreaMail no longer uses Google Chat for
  this account. To remove its access, open your Google Account's
  third-party access page."
- **Token use:** the Chat access token goes only to `chat.googleapis.com`,
  and once, at consent, to Google's userinfo endpoint for the account
  check; never to Gmail endpoints. `ChatGrant` keeps only scopes with the
  `…/auth/chat.` prefix, as `CalendarGrant` keeps `calendar` ones. The
  consent request never sets `include_granted_scopes`.
- **HTTP layer:** `GoogleHTTP.configuration` (ephemeral, no URL cache), so
  no Chat response lands in an on-disk cache.
- **Account check:** the grant is accepted only if `userinfo.email` matches
  the account it is attached to: the browser may be signed in to another
  Google account, as for Calendar.
- **Cache:** DEC-019 deletes (9.3). Physical limits (SSD, backups) as in
  `SECURITY.md`.
- **Avatars:** not loaded in v1, so no request to Google's image hosts
  reveals when a conversation is opened.

## 15. Errors, offline, rate limits [P]

| Case | Behaviour |
|---|---|
| Offline (`ConnectivityMonitor`) | Cached list and messages, read-only; header "Offline · as of 10:42"; Send disabled; no polling |
| Stale data (last poll older than two periods) | "Updated 10:42" in the list header, per account in the unified view |
| 401, `invalid_grant` (7-day Testing expiry included) | Grant marked "needs reconnect"; banner "Reconnect Google Chat for this account" opening Settings; cache kept read-only for at most 7 days, then wiped (section 7) |
| 403 that is not a rate limit | Section 7: polling stops, cache wiped, "Google Chat isn't available for this account" |
| 403 with a rate-limit reason (`rateLimitExceeded`, `userRateLimitExceeded`) | As 429, like `CalendarClient` |
| 404 on a space | Space and its messages removed from the cache (left or deleted) |
| 429, `RESOURCE_EXHAUSTED` | Per-account pause with backoff (9.2); the list header says "Google Chat is busy. Retrying in N s" only after a minute |
| 5xx, timeout on read | Next round; backoff after two |
| Timeout or 5xx on send | Retry once with the same `messageId`/`requestId`; then "Not sent. Retry" (10.5) |
| 400 on send (too long, policy) | "Not sent" with Google's reason token; text kept in the message bubble |

## 16. Accessibility and keyboard [P]

- **List:** each row is one element, read as "Ada, direct message, 3
  unread, mentioned you, last message 10:42: text…". The unread and
  mention state is in the label, never only a dot or colour.
- **Conversation:** each message is one element, read as "Ada, 10:42:
  text", with "Edited" when `lastUpdateTime` > `createTime`. The "Unread"
  line is an element. The compose box is labelled "Message Ada".
- **Rail button:** label "Chat", value "3 unread conversations".
- **New messages:** in the open conversation, announced with an
  accessibility notification of lowest priority, "New message from Ada".
  The name is said even when notifications are generic: VoiceOver speaks
  only to the user at the screen, while a notification can show on the
  lock screen.
- **Keys:**
  - ⌥⌘J Chat;
  - `j`/`k`, arrows, Return;
  - Shift+↑/↓ unread;
  - ⌘S focus compose;
  - Esc leaves compose;
  - Enter send, Shift+Enter new line;
  - ⌘[ back in list-only mode.
- **No mail shortcuts in the Chat panel:** with the focus in the panel
  (`ChatPanelKeys`, by the first responder's place in the window), every
  key goes to the panel and none to mail, so archive, delete and the
  others cannot fire on a chat row. With the focus in mail, keys act on
  mail as without the panel.
- **Dynamic text size and contrast:** the list and the conversation use
  the mail list's fonts and the system colours.

## 17. Demo data and tests [P]

- **Demo:** `ChatDemo` with two demo accounts:
  - three DMs (one unread, one with history off);
  - one group chat;
  - two spaces (one with thread replies, one with a mention of the user);
  - messages covering every format of 5.3: a `<url|text>` link, a card
    placeholder, an attachment placeholder, a deleted message (absent),
    an edited message;
  - names `ada@example.com`, `bo@example.com` and so on.

  Served by a fake transport through the real integration and cache on an
  in-memory database. Sends are echoed back by the fake.
- **Unit tests** (fake transport, no network):
  - grant parsing and partial grants;
  - polling cadence and backoff;
  - generation check on disconnect;
  - window replacement, deletes, `HISTORY_OFF` purge, 200 and 30-day caps;
  - account removal leaves no row;
  - unread computation (own messages ignored);
  - read-state bodies;
  - markup parser and link rule;
  - `messageId` reuse on retry;
  - notification text and identifiers;
  - the no-logging scan and the behavioural AI/MCP/search isolation test;
  - annotation ranges out of bounds, link host extraction (userinfo, IDN,
    look-alike text), parser on adversarial input (deep nesting, long
    runs) within a time bound.
- **UI tests** (CI only, `DREAMAIL_CHAT=YES`, demo):
  - the rail button sits above the gear and shows the badge;
  - the panel opens and closes (button, ⌥⌘J, Esc) without moving the
    mail columns; full screen and back; dividers with the panel open;
  - open a conversation: the dot clears after the dwell;
  - send in demo: the message appears;
  - VoiceOver labels via identifiers.

## 18. Risks [P]

| Risk | Mitigation |
|---|---|
| Personal @gmail.com users cannot use the API through this client (§1, item 1) | Quick check 6.4 first, then PR 1 (small) and C-129 before any UI. If it fails, the feature is not built and that is recorded (DEC-116) |
| The owner's personal project cannot configure the Chat app, so sending and mark-read are impossible (§1, item 2) | Part of C-129; same outcome as above (DEC-116) |
| Restricted scope: weekly re-consent in Testing, verification before any public release | Same as Gmail today; stated in Settings' help text. No server, so no security assessment clause [A] |
| Disconnect leaves the grant live at Google | Revoke when C-129 shows it is safe for Gmail; otherwise say so in Settings (section 14) |
| Polling latency (up to 3 s for the open conversation, 37 s for the list on screen, about 4 min in background) feels slow next to Gmail's push | Cadence table 9.2; the owner can tighten it within quota; Events API rejected for cause (9.1) |
| Quota is per project, shared by all test users | At most 100 users; 9.2's worst case, counted per bucket (message reads, read-state reads), stays well below 3,000 each; backoff per account |
| Unread disagreement with Google for thread replies | Stated limit (12); C-131; thread read state with threads |
| Message text from others (links, look-alike text, bidi tricks) | Native rendering, link host shown, invisible characters stripped (11) |
| Chat content leaking into AI, MCP, search, logs, notifications | Section 14 with tests that fail the build |
| Private messages at rest | Encrypted DB, bounded cache, `HISTORY_OFF` honoured, DEC-019 deletes |
| A send retried twice | Client `messageId` + `requestId` (10.5) |
| The panel breaks mail layout or split dividers (C-100 history) | A card overlay, the columns untouched; UI tests of the columns and dividers with the panel open |
| Single-key mail shortcuts firing on chat rows | `ChatPanelKeys` routes keys by focus, with a unit test (16) |

## 19. Deferred, with reasons

| Item | Why not in v1 |
|---|---|
| Attachments (view, download, send) | Download needs `chat.messages.readonly` plus the media endpoint and storage rules for files from others; upload (`media.upload`) accepts `chat.messages.create`, already asked for, so the cost is the UI and the rules for storing files from others, not a new consent. Placeholder with "Open in Google Chat" meanwhile |
| Reactions | Needs `chat.messages.reactions` scopes (a new consent) and a picker; read-only counts would be possible but half a feature |
| New conversations (DM, group, space) | Needs `chat.spaces` or `chat.spaces.create`, people search (Directory or People API, another scope) |
| Presence | No presence in the Chat API with user auth [A]; Gmail's status needs other surfaces |
| Threaded replies | Thread view, thread read state (`getThreadReadState`), `messageReplyOption`; doubles the conversation UI |
| Edit and delete own messages | Done (DEC-154) with `chat.messages`, a wider restricted scope (it also edits and deletes any message the user may): the app uses it on the user's own messages only |
| DMs with Chat apps (`singleUserBotDm`) | Gmail shows them in a separate "Apps" area, not among DMs (10.3); they come with the sections |
| Chat sections in the sidebar (Home, DMs, Spaces), "@" mention marker, Mark as unread | Beyond the owner's v1 list; Mark as unread rests on unverified API behaviour (an earlier `lastReadTime`, §23 item 3) |
| Mentions, Starred, Unread views, search in chats | Mentions view needs per-message indexing; Starred is not in the API [A]; search would need a separate Chat index, kept out of mail search by section 14 |
| Avatars | Remote images; initials keep the privacy rule simple (20.8) |
| Per-space notification settings, mute | Another scope [A]; generic notifications cover v1 |
| Formatting toolbar, emoji picker, custom emoji | Text first; Chat markup typed by hand works |
| Workspace Events API (push) | Section 9.1 |
| Calls and Meet from Chat | Out of the mail client's scope |

## 20. Decisions approved by the owner

Approved on 2 December 2026, as written below, with the owner's changes:
personal accounts only, notifications as Gmail, Dock badge for mail only.
Recorded in Italian in `docs/registro-decisioni.md` as DEC-116 to DEC-121.

1. **Personal accounts only; feasibility decides (owner's decision).**
   - Chat is offered only on personal @gmail.com accounts; Workspace
     accounts are excluded, with their admin controls.
   - Order: the quick check of 6.4 first, then PR 1 (connect and count
     only), then C-129 on DreaMail's own project.
   - If the check or C-129 shows that a personal account cannot use the
     Chat API with DreaMail's client, the feature is not built, and that
     is recorded. The same applies if the personal project cannot
     configure the Chat app (no send, no mark-read). No fallback to
     Workspace.

   DEC-116.
2. **Scopes:** `chat.spaces.readonly`, `chat.messages.readonly`,
   `chat.messages.create`, `chat.memberships.readonly` (dropped if C-129
   shows names without it), `chat.users.readstate`, plus `userinfo.email`;
   separate per-account consent like Calendar, personal accounts only.
   Not `chat.messages`.
   DEC-117.
3. **Entry and layout:** app DMs not listed (Gmail shows them in an
   "Apps" area); never-used spaces (epoch `lastActiveTime`) at the bottom;
   button in the account rail above the gear, with
   the unread-conversation badge; Chat mode with mail's
   sidebar unchanged and one conversation list in the middle column,
   conversation and compose box in the reading pane; unified view merges
   accounts; ⌥⌘J. DEC-118. **Changed by the owner on 3 December 2026:**
   a Chat panel docked like the compose card replaces the Chat mode;
   the mail columns stay (10.2).
4. **Polling:** 3 s open conversation (DEC-152) and 30 s list with Chat on screen,
   60 s app active, 180 s background, 300 s Low Power; per-account
   backoff up to 64 s. DEC-119.
5. **Cache:** newest 200 messages per conversation, at most 30 days;
   `HISTORY_OFF` spaces 24 h; deleted messages removed, not shown;
   unsent text not stored; deleted with account or Chat connection.
   DEC-119.
6. **Lost grant:** cache kept read-only at most 7 days when the grant
   only needs reconnecting; wiped at once when Google refuses the account
   or the app (recommended, DEC-019). Part of DEC-119.
7. **Notifications and badge (owner's decision):**
   - Per account, "Allow chat notifications", on by default, as Gmail
     (https://support.google.com/mail/answer/7655718).
   - When on, notifications for DMs, group chats and @mentions. They are
     mail notifications: the same system and the same generic rule
     (DEC-014, DEC-056; sender and space name only with "Show sender and
     subject in notifications"; never the text). Focus and Do Not Disturb
     are respected.
   - When off, only the indicator on the Chat button: a number for unread
     DMs and @mentions, a dot for other space activity.
   - The Dock badge counts mail only.

   DEC-120.
8. **Avatars:** initials only in v1 (recommended), or Google profile photos
   from Google's image hosts, downscaled into the encrypted DB as
   `AccountPhoto`. Part of DEC-118.
9. **Privacy:** Chat data never in AI, Ask AI, MCP, mail search, logs.
   DEC-121, the Chat twin of DEC-113. Ask AI stays available with the
   Chat panel open (owner's decision of 3 December 2026).
10. **Links in messages:** text plus visible host, full URL in the tooltip
    (recommended), or the bare URL as in plain-text mail. Part of DEC-121.
11. **PR order:** section 21, connect-and-count first.

## 21. PR plan

Tiers as in `CLAUDE.md`. All behind `DREAMAIL_CHAT`.

| # | PR (branch) | Content | Tier | Size | Tests |
|---|---|---|---|---|---|
| 1 | `feature/chat-connect` | `ChatFeatures`, `ChatAuthorization` and `ChatGrant`, Keychain token, Settings → Accounts "Connect Google Chat" / "Disconnect"; `ChatClient.spaces` and `readState`; after connecting, Settings shows "N conversations, M unread" (counts only, nothing stored, nothing shown of content). Enough for C-129 | Standard (auth, network) | S | Fake transport: grant parsing, partial grants, 401/403/429, switch off refuses everything, account-mismatch refused, not offered on non-`gmail.com` accounts |
| 2 | `feature/chat-shell` | Rail button and badge (from demo), Chat panel docked like the compose card (owner's change of 3 December 2026), list and conversation views, compose box (Send wired to the fake only), markup renderer and link rule, demo data, CI UI job with `DREAMAIL_CHAT=YES`. No real network, no storage | Standard (CI change) | M | UI: button above the gear, panel opens and closes without moving the mail columns, full screen and back, dividers with the panel open; unit: markup parser, link rule, bidi stripping, key routing with the panel |
| 3 | `feature/chat-readonly` | Cache migration, `ChatSync` polling and backoff, generation checks, read state, unread dots and badge, mark read on open, Mark as read, offline and staleness, purge rules, no-logging and no-AI/MCP tests. Consent with the read scopes only (`chat.spaces.readonly`, `chat.messages.readonly`, `chat.memberships.readonly`, `chat.users.readstate`); an account connected with PR 1's scopes asks to reconnect. Settings' "Count Again" goes (owner's request): the line "N conversations, M unread" follows the polling | Standard (network, storage, deletion) | L | Fake transport: merges, a failed page of `spaces.list` deletes nothing, 200/30-day caps, `HISTORY_OFF`, deletes, disconnect and account removal purge, unread rules, cadence |
| 4 | `feature/chat-send` | `messages.create` with `client-` id and `requestId`, sending/failed states, retry, length limit, read state after send | Standard (network, writes) | S | Request bodies, idempotent retry, 400/429/5xx, offline disabled, no send without the scope |
| 5 | `feature/chat-notifications` | "Allow chat notifications" per account (on by default), chat through the mail notification path and its generic rule, indicator only when off, background cadence, withdrawal on read/switch off/disconnect/removal | Standard (notifications, privacy) | S | Text per "Show sender and subject" setting, nothing posted when off, identifiers hashed, withdrawal |
| 6 | `feature/chat-accessibility` | VoiceOver labels and announcements, Shift+↑/↓, ⌘S, final keyboard pass | Low risk | S | UI tests by identifier and label |

PR 1 comes first, after the quick check of 6.4, because it answers the
feasibility question (§1, item 1) for the price of a small PR. If C-129
fails, PRs 2–6 are not done and PR 1 is reverted (the switch keeps it out
of the shipped build meanwhile).

## 22. Manual checks (proposed C-ids)

Next free after C-128 on `origin/main` (checked 2 December 2026).

- **C-129** Feasibility (PR 1): the owner's project has the Chat API
  enabled, the scopes of 6.3 and the Chat configuration (note whether the
  personal project could save that page). Connect Chat on a personal
  @gmail.com account. Note:
  - the consent screen's scope list;
  - whether consent succeeds;
  - the counts shown;
  - for DMs, whether `spaces.list` and members return display names
    (decides `chat.memberships.readonly`).

  Then disconnect: the Keychain item and Settings' state go. Revoke the
  Chat refresh token at `oauth2.googleapis.com/revoke` and check whether
  the Gmail sign-in of the same account still works (decides section 14's
  revoke on disconnect).
- **C-130** Layout and list against Gmail web, same account side by side
  (a Workspace account in DreaMail offers no Chat connection):
  - rail button above the gear, badge count;
  - list order, names of DMs, group chats and spaces;
  - no DM with a Chat app in the list; never-used DMs at the bottom;
  - last-message line;
  - dots and bold;
  - the panel as a card beside the compose card, mail columns unchanged
    in all four layout modes, dividers dragged (C-100);
  - full screen and back;
  - ⌥⌘J and Esc.
  In the plan as C-130, with demo data for PR 2.
- **C-131** Unread and read state:
  - a message sent from another account shows a dot within 30 s with
    Chat on screen;
  - opening clears it after 1 s, and Gmail web shows it read;
  - reading on the web clears DreaMail's dot at the next poll;
  - a thread reply in a space: note where Google and DreaMail disagree.
- **C-132** Rendering:
  - bold, italic, strike, code, code block, bullets;
  - a `<url|text>` link shows its host and opens the browser;
  - a mention shows the name;
  - a card and an attachment show their placeholders;
  - an edited message says "Edited";
  - a message deleted on the web disappears when the conversation is
    reopened.
- **C-133** Sending:
  - Enter sends, Shift+Enter new line;
  - the message appears on the web once (also with Wi-Fi cut during the
    send and restored);
  - over-long text refused;
  - offline Send disabled.
- **C-134** Offline and deletion:
  - Wi-Fi off: cached conversations readable, staleness note;
  - a `HISTORY_OFF` DM's messages gone after 24 h;
  - disconnect Chat and remove an account: list, badge, notifications and
    cache empty.
- **C-135** Notifications, against Gmail web's chat settings:
  - "Allow chat notifications" is on for a newly connected account;
  - generic text by default, on the lock screen too;
  - sender and space name shown only with "Show sender and subject in
    notifications" on, never the text;
  - a DM and a mention in a space notify; an ordinary space message does
    not;
  - no notification for the open conversation or own messages;
  - with a macOS Focus on, nothing appears; it shows in Notification
    Center afterwards as a mail notification would;
  - switch off: no notification, the Chat button still shows its number
    for a DM and a mention and a dot for other space activity;
  - background delay within about 4 minutes.
- **C-136** Privacy and VoiceOver:
  - Ask AI, open beside the Chat panel, never answers from chat text;
  - MCP tools and mail search find no chat text;
  - `diagnostics.log` after a session holds no names, ids or text;
  - VoiceOver reads rows, unread and mention state, messages, the compose
    box label.

## 23. Open questions, and what could not be verified

The decisions of section 20 are approved (DEC-116 to DEC-121).

Not verified on an official page (each [A] above; the main ones):

1. Whether a personal @gmail.com account can use the Chat API through
   DreaMail's client and project (§1, item 1). Through Google's own
   client, `spaces.list` works (6.4, owner's check). C-129 answers the
   rest: our client, the Chat app, messages.
2. Whether a personal Cloud project can fill in the Chat API
   configuration page (needed to send and mark read). C-129 answers it.
3. Whether `updateSpaceReadState` accepts a time earlier than the newest
   message (needed for a later "Mark as unread").
4. What the "Try it!" panel of 6.4 uses (Google's project and client is
   assumed), and the exact error a personal account would get if refused.
5. Whether `displayName` is populated for DM members with user auth (the
   two official pages disagree in wording, 5.2).
6. Gmail web details: bold unread rows, how the Chat badge draws the
   number and the dot, list order, the default of "Allow chat
   notifications" (on, per the owner).
7. How messages of `HISTORY_OFF` spaces disappear from `messages.list`
   after 24 h (assumed: they stop being listed).
8. Whether Chat events in the Workspace Events API are GA and open to
   personal accounts (not needed with polling).
9. Whether DreaMail's notifications are silenced by Google Chat's own "Do
   not disturb" status or a muted space (they are not in v1: section 13).
