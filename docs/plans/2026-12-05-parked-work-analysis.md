# Parked work: analysis and PR plan

Status: analysis only, 5 December 2026, at the owner's request. Nothing is implemented. Source list: "Other parked work" in `docs/plans/2026-12-05-chat-send-and-reactions.md`. Every fact about Google or Anthropic links to the official page it comes from; points no official page confirmed are marked **unverified**.

## Summary

1. **Chat images and attachments** need no new scope: `media.download` works with `chat.messages.readonly`, which the app already holds. Drive-file attachments would need `drive.readonly` (restricted): open them in the browser instead.
2. **Chat link previews:** the API gives no title or image for web links. `RICH_LINK` covers only Drive, Chat, Meet and Calendar objects. A web preview would mean fetching the page from the Mac.
3. **Chat sender photos** need no new scope: the `User` resource has `avatarUrl`. The app does not decode it yet.
4. Items 1–3 conflict with DEC-121 ("native text, no remote content"). The owner must amend it first.
5. **Contacts:** completion today is mined from synced mail only. That covers 90 days, From/To/Cc, and the top 2000 addresses. Gmail's "Other contacts" need the People API with `contacts.other.readonly`; saved contacts need `contacts.readonly`. Neither scope is restricted.
6. Gmail web has no Contacts icon in the left rail; Contacts sits in the right side panel. The owner asked for the rail, so the plan follows the owner.
7. **AI:** most of it already exists. The app has a provider layer (Anthropic, OpenAI-compatible, Ollama) with keys in the Keychain, plus "Draft with AI", Rewrite/Shorten/Tone, reply chips and streaming. It is all switched off in shipped builds by DEC-011.
8. What is missing for "as Gmail": a "Help me write" prompt bar with Refine options, and AI inline suggestions. These would reuse the existing grey ghost text that Tab accepts.
9. **Plan:** 11 small PRs, 4 decisions for the owner. The Google Cloud console work is one consent-screen update, adding the People API and 2 contacts scopes.

## Index

- [1. Chat: link previews and images](#1-chat-link-previews-and-images)
- [2. Chat: senders' profile photos](#2-chat-senders-profile-photos)
- [3. Contacts](#3-contacts)
- [4. AI through an API](#4-ai-through-an-api)
- [5. Decisions for the owner](#5-decisions-for-the-owner)
- [6. Google Cloud console work](#6-google-cloud-console-work)

---

## 1. Chat: link previews and images

### 1.1 What the code has

- **Wire model:** `GChatMessage` in `Sources/DreaMail/Chat/ChatClient.swift` (around line 230) decodes these fields:
  - `name`, `sender`, `createTime`, `lastUpdateTime`, `text`, `threadReply`
  - `annotations` (only `type` and `userMention`)
  - `attachment` (only `contentName`)
  - `cardsV2` and `deletionMetadata` (presence only)
- **Ignored fields:** `formattedText`, `attachedGifs`, `accessoryWidgets`, the `RICH_LINK` payload, annotation `startIndex`/`length`, attachment `contentType`/`thumbnailUri`/`downloadUri`/`attachmentDataRef`/`source`.
- **Storage:** `ChatMessageRecord` in `Chat/ChatStore.swift` (table `googleChatMessage`, migration v84). `ChatStore.record(_:)` turns cards and attachments into a placeholder string ("Message with a card", "Attachment: name"). No attachment metadata is stored.
- **Rendering:** `ChatPanelMessageRow` in `UI/ChatPanelView.swift`.
  - `ChatMarkup.parse` (`Chat/ChatText.swift`) handles `<url|text>` and Markdown links.
  - `ChatLinkRule` allows http, https and mailto, and shows the host.
  - Bare URLs in `text` are not turned into links, because `formattedText` is not used.
  - No image view, no preview.
- **Image infrastructure to reuse:**
  - `Store/RemoteImageCache.swift`: table `remoteImage`, encrypted DB, 200 MB LRU, keyed by URL hash.
  - `Support/RemoteImageFetch.swift`: an ephemeral session without cookies, plus a host policy.
  - `Store/InlineImageCache.swift`: for `cid:` images.
  - Google requests set `Authorization: Bearer` inline in each client (for example `ChatClient.swift` around line 365), through `Gmail/GoogleHTTP.swift`. The Chat token comes from `ChatTokenSource`, an actor with its own Keychain refresh token.
- **Decisions in force:**
  - DEC-121: Chat content never reaches AI, MCP, search or logs. Messages show "as native text, without remote content".
  - `docs/chat-analysis.md` §11 and §19 deferred previews and attachments.
- **Tests:** UI tests in `Tests/DreaMailUITests/ChatSwitch/ChatPanelUITests.swift` run only in the CI Chat job (`DREAMAIL_CHAT=YES`). Demo data comes from `Chat/ChatDemo.swift`. Unit tests inject `ChatTransport` fakes.

### 1.2 What Google provides

- **Message resource** (https://developers.google.com/workspace/chat/api/reference/rest/v1/spaces.messages):
  - Annotation types: `USER_MENTION`, `SLASH_COMMAND`, `RICH_LINK`, `CUSTOM_EMOJI`.
  - `richLinkMetadata` holds `uri`, `richLinkType` (`DRIVE_FILE`, `CHAT_SPACE`, `GMAIL_MESSAGE`, `MEET_SPACE`, `CALENDAR_EVENT`) and one typed data object, for example `driveLinkData` with `mimeType`.
  - It has **no title, image or thumbnail**. A link to an ordinary website carries no preview data in the API.
  - `attachedGifs[].uri` is the URL that hosts the GIF.
  - `cardsV2` and `accessoryWidgets` come only from Chat apps.
- **Attachment resource** (https://developers.google.com/workspace/chat/api/reference/rest/v1/spaces.messages.attachments):
  - Fields: `contentName`, `contentType`, `attachmentDataRef.resourceName`, `driveDataRef`, `source` (`UPLOADED_CONTENT` or `DRIVE_FILE`), `thumbnailUri`, `downloadUri`.
  - The two URIs are meant for "a human user"; apps "shouldn't use this URL to download attachment content".
- **Download** (https://developers.google.com/workspace/chat/api/reference/rest/v1/media/download, https://developers.google.com/workspace/chat/download-media-attachments):
  - Request: `GET https://chat.googleapis.com/v1/media/{attachmentDataRef.resourceName}?alt=media`.
  - Scope: `chat.messages.readonly` or `chat.messages`. The app already has the first.
  - `Range` is supported.
  - Drive files are not served by this call: they need the Drive API.
- **Scopes:**
  - `chat.messages.readonly` is **restricted** (https://developers.google.com/workspace/chat/authenticate-authorize).
  - `drive.readonly` is **restricted**; `drive.file` is non-sensitive but limited to files the app opened or created (https://developers.google.com/workspace/drive/api/guides/api-specific-auth). Drive attachments should therefore open in the browser, not download.
- **Quotas** (https://developers.google.com/workspace/chat/limits):
  - Per project: 3,000 attachment reads (`attachments.get`, `media.download`) per minute.
  - Per space: 15 reads per second, shared with message reads.
  - No per-user quota. Over the limit, HTTP 429: back off.
- **Google Chat attachments** (https://support.google.com/chat/answer/7651457): up to 200 MB per file; up to 20 images or videos per message. Image formats: BMP, GIF, JPEG, PNG, WBMP, HEIC.
  - No official help page describes how link previews or inline images look (**unverified**). The reference is the Google Chat web client itself:
    - images as a thumbnail grid inside the message, which opens a full-size viewer;
    - other files as a card with icon, name and type;
    - web links followed by a preview card (site, title, image), which the sender can remove.

### 1.3 Proposal

- **Images and files (PR C1):**
  - Decode `attachment[]` in full; store `contentType`, `resourceName`, `source` and size in a new `googleChatAttachment` table.
  - Images (`image/*`, `UPLOADED_CONTENT`) are downloaded with `media.download`, downscaled, and kept in the encrypted image cache. They show as a thumbnail grid; a click opens the full image (Quick Look).
  - Other files show as a card with icon, name and type; a click downloads to the attachment cache and opens the file.
  - Drive files show as a card that opens in the browser.
  - GIFs (`attachedGifs`) show as images from their hosting URL, under the remote-image host policy.
- **Google rich links (PR C2):**
  - `RICH_LINK` for Drive, Meet, Calendar and Chat shows as a chip with the object type icon and the link.
  - No network call, because the API gives no title.
  - Bare URLs become links: use `formattedText` or link detection.
- **Web link previews (PR C3, only if the owner wants them):**
  - The Mac fetches the page's Open Graph tags (`og:title`, `og:image`, `og:site_name`). This would reuse the ephemeral session: no cookies, https only, a size cap, a time-out, cache in the encrypted DB.
  - **Privacy cost:** Google Chat fetches previews on Google's servers. Here the Mac contacts every linked site when the message is shown, which reveals the user's IP and the fact that the message was read. This is the same trade as DEC-033 for remote images.

### 1.4 PRs

| PR | Branch | Tier | Depends on | Risk | UI tests (visible) | CI rounds |
|---|---|---|---|---|---|---|
| C1 Images and files | `feature/chat-attachments` | Standard (network, storage, auth download) | DEC-121 amended | Auth token on the download request only to `chat.googleapis.com`; size and type limits; cache purge on account removal (DEC-020 pattern) | Demo message with 2 images shows a 2-thumbnail grid; a file card shows name and type; a click opens the viewer. keepAlways screenshots. | 1–2 |
| C2 Rich-link chips and bare links | `feature/chat-rich-links` | Low risk (no network, no storage) | none | Parsing indices in UTF-16 | Demo Drive link shows a chip with the Drive icon; a bare URL is clickable and shows its host | 1 |
| C3 Web link previews | `feature/chat-link-previews` | Standard (network to third-party hosts) | C1 (cache), owner's decision Q1 | Tracking, SSRF-like fetches of local addresses (refuse private IP ranges), large pages | A demo link shows a card with title, site and image; with the setting off, no card | 2 |

---

## 2. Chat: senders' profile photos

### 2.1 What the code has

- **Decoding:** `GChatUser` decodes `name`, `displayName` and `type`; `avatarUrl` and `email` are ignored. `ChatMemberRecord` stores no photo (`docs/chat-analysis.md` §9.3).
- **Rows:**
  - Message rows have no avatar. Consecutive messages are grouped by `startsGroup` (same sender within 5 minutes, `UI/ChatPanelView.swift` around line 452).
  - DM rows in the list use `AccountAvatarView` with initials.
- **Reusable code:** `Support/AccountPhoto.swift` already fetches, downscales (under 56 px, PNG) and stores the signed-in account's own photo.
  - Table: `accountPhoto` in the encrypted DB.
  - Hosts are restricted to `lh3`–`lh6.googleusercontent.com`.
  - Requests carry no token or cookies.
  - It refreshes every 24 h.
  - `AccountAvatarView` shows the photo or the initials.

### 2.2 What Google provides

- **The User resource** (https://developers.google.com/workspace/chat/api/reference/rest/v1/User) has `avatarUrl`.
  - With user authentication it is filled in only in the message `sender`, in annotations and in `Membership` resources, and only for users who share a space or have prior affinity. Otherwise `isAnonymous` can be true.
  - `users/{id}` is the same id as the People API person id.
- **Fallback:** People API `people.get` on `people/{id}` with `personFields=photos` (https://developers.google.com/people/api/rest/v1/people/get).
  - Public data needs no scope; private data needs one of `contacts*`, `directory.readonly`, `userinfo.profile`, and similar.
  - `userinfo.profile` is already in the Gmail sign-in, but on a different token from Chat's.
  - Photo size: append `sz=<px>` to `Photo.url`. `default=true` marks a generated letter avatar (https://developers.google.com/people/api/rest/v1/people).
- **No new scope** is needed for the main path. Whether photo URLs need authentication is not documented (**unverified**). The account photo is fetched without a token today, which works.
- **Google Chat:** the sender's round photo sits at the left of the first message of a group, with the name and time on the same line; later messages in the group have no photo. No help page describes it (**unverified**; the reference is the Chat web client).

### 2.3 Proposal and PR

- Decode `avatarUrl` from `sender` and memberships, and store it on `ChatMemberRecord`.
- Download through the `AccountPhoto` pipeline: same host allowlist, same downscale, a new `chatAvatar` table keyed by user id, refreshed every 24 h. Purge with the account.
- Show the photo at the start of each group (32 pt) and in DM rows. Fall back to initials when the photo is missing, fails, or is a default.
- People API fallback: not in this PR. Add it only if C-checks show many senders without `avatarUrl`.

| PR | Branch | Tier | Depends on | Risk | UI tests | CI rounds |
|---|---|---|---|---|---|---|
| C4 Sender photos | `feature/chat-sender-photos` | Standard (network, storage) | DEC-121 amended | Hosts outside the allowlist refused; no token sent to image hosts | Demo group shows a photo at the first message only; a sender without a photo shows initials; DM rows show the photo | 1–2 |

C1, C2 and C4 are independent and can share one train.

---

## 3. Contacts

### 3.1 What the code has

- **Source:** completion uses only headers of mail already in the local DB. `MailStore.swift` around line 2564 says: "Contacts (derived from synced mail; no extra Google scopes)". There is no People API, no `contacts*` scope and no `CNContactStore`.
- **Logic:** `enum ContactMiner` in `Support/ContactMiner.swift`.
  - It reads From, To and Cc from table `message`. Weight: +5 on mail with the `SENT` label, +1 otherwise. Spam and Trash are skipped.
  - It keeps the top **2000** by weight.
  - Matching is a case-insensitive substring of name or address. It returns **6** results.
- **Storage:** an in-memory weight map (`contactWeights`), plus a high-water rowid in UserDefaults. Every launch does a full re-mine.
- **UI:** `TokenAddressField` (`UI/AddressField.swift`). It is used by compose To/Cc/Bcc, calendar guests, VIP add in Settings, and the Contacts section of the `/` search panel.
- **Why Gmail's addresses are missing** (inferred from the code):
  1. Only the sync window is mined: `newer_than:90d` by default (`Gmail/SyncEngine.swift`). Older mail is pruned locally, so people last emailed earlier disappear.
  2. Bcc is never mined, although `bccHeader` is stored.
  3. The list stops at 2000 by weight.
  4. Gmail's server-side "Other contacts" and saved contacts are never read.
  5. A new account has no suggestions until its first sync.
- **Rail:** `struct AccountRail` (`UI/AccountRail.swift`).
  - Its `bottomArea` stacks a divider, `ChatRailButton` (when Chat is on) and the Settings gear.
  - A comment there already reserves the place: "a later link (contacts, chat, calendar) goes in the stack above it".
  - `ChatPanelUITests.testButtonSitsAboveTheGearWithTheBadge` checks that Chat sits directly above the gear, so a Contacts button must go **above Chat**.
- **No contacts UI:** there is no contacts view, no contact card, and no sender photo in mail (initials only).
- **Related decisions:**
  - DEC-090 left "Add sender to Contacts" out of the message menu.
  - DEC-117 and DEC-104 set the pattern for a new scope: a separate consent per account, its own refresh token in the Keychain.

### 3.2 What Google provides

- **Other contacts:** `otherContacts.list` (https://developers.google.com/people/api/rest/v1/otherContacts/list).
  - Scope: `contacts.other.readonly`.
  - `readMask` allows `names`, `emailAddresses`, `phoneNumbers`, `photos`, `metadata`.
  - `pageSize` up to 1000.
  - Sync: `requestSyncToken=true` returns `nextSyncToken` on the last page; later calls with `syncToken` return only changes, with deletions marked `metadata.deleted=true`. Tokens expire **7 days** after the full sync; then the call fails with `EXPIRED_SYNC_TOKEN` and a full sync is needed.
  - A 429 can occur on the first page of a full sync.
- **Searching other contacts:** `otherContacts.search` (https://developers.google.com/people/api/rest/v1/otherContacts/search).
  - Prefix match, at most 30 results.
  - It needs a warm-up request with an empty query. A local cache is the better fit for completion as you type.
- **Saved contacts:** `people.connections.list` (https://developers.google.com/people/api/rest/v1/people.connections/list).
  - Scope: `contacts.readonly` (or `contacts`).
  - Same paging and sync-token rules.
  - `personFields` covers names, emailAddresses, phoneNumbers, photos, organizations and more.
- **Workspace directory:** `people.listDirectoryPeople` and `searchDirectoryPeople` with `directory.readonly` (https://developers.google.com/people/api/rest/v1/people/listDirectoryPeople). This is for Workspace accounts only.
- **Sync guide** (https://developers.google.com/people/v1/other-contacts, https://developers.google.com/people/v1/contacts):
  - Do a full sync, keep the token, sync incrementally.
  - On an expired token (HTTP 410 in the sample), do a full sync again.
  - Writes may take minutes to show up in sync.
- **Scope classification:**
  - Contacts scopes are **not restricted**: the Workspace user-data policy defines restricted scopes only for Gmail, Drive, Chat and Meet (https://developers.google.com/workspace/workspace-api-user-data-developer-policy).
  - Whether they are **sensitive** is not stated on any official page found (**unverified**). The Cloud console's Data Access page shows it when the scope is added.
  - Sensitive-scope verification: brand verification, a justification per scope and a demo video, with review in up to 10 days. It is not required for testing or personal use (https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification).
- **Testing status:** refresh tokens expire after **7 days** for an external app in "Testing" (https://developers.google.com/identity/protocols/oauth2, https://support.google.com/cloud/answer/15549945). The app already asks for restricted Gmail and Chat scopes, so contacts scopes do not change its verification class.
- **Quotas:** the People API per-minute read limits are not published on any page found (**unverified**: Cloud console → People API → Quotas). One full sync per account plus an incremental sync per mail sync is far below any plausible limit.

### 3.3 What Gmail does

- Gmail suggests addresses from saved contacts, "Other contacts" and, in Workspace, the domain directory.
  - Ranking uses "a variety of signals related to your contacts and interactions", for example starred contacts and recent email (https://support.google.com/contacts/answer/7345608).
- Sending to a new person adds them to "Other contacts". The setting "Create contacts for auto-complete" lets the user turn this off (https://support.google.com/contacts/answer/1069522).
- Google Contacts shows "Other contacts" in its left menu, on the computer only.
- **Contacts placement:** Gmail web opens Contacts from the **right side panel** (Calendar, Keep, Tasks, Contacts). The left panel switches only between Gmail, Chat and Meet (https://support.google.com/mail/answer/11555490). The owner asked for a rail icon next to Settings and Chat, so the plan follows the owner. It goes above Chat, because of the existing test.

### 3.4 Proposal

- **Union of sources.** Completion merges:
  - mined mail (the current logic, with Bcc added);
  - saved contacts;
  - other contacts;
  - the directory (Workspace only, if Q4 says yes).
- **Ranking:** saved and starred contacts first, then mined weight, then other contacts. Gmail does not publish its formula. Matching stays substring on name and address.
- **Local cache:** a `contact` table in the encrypted DB, per account: resource name, source, names, addresses, photo URL, updated.
  - Full sync on consent, then incremental with the sync token after each mail sync; full sync again on `EXPIRED_SYNC_TOKEN`.
  - Purged on account removal.
  - Contacts stay out of AI context and MCP, like DEC-113 and DEC-121 (Q3).
- **Consent:** a separate consent per account ("Connect contacts"), its own refresh token, as Calendar and Chat do (DEC-117).
  - Offered from the Contacts view and from Settings → Accounts.
  - Without it, completion works as today.
- **Contacts view:**
  - A rail button above Chat (`person.2` symbol, id `accountRail.contacts`) opens a panel in the style of the Chat panel.
  - The panel has a search field and two sections, "Contacts" and "Other contacts".
  - Each row shows photo or initials, name and address. A click starts a new message, as Google Contacts' email button does.
  - Read-only first: no editing, no "add to contacts". Editing needs `contacts` (read and write) and is a later PR.
- **Side benefit:** contact photos can later replace initials for mail senders (`MessageAvatar.resolve`). That is a separate PR.

### 3.5 PRs

| PR | Branch | Tier | Depends on | Risk | UI tests | CI rounds |
|---|---|---|---|---|---|---|
| K1 Mining fixes | `fix/contacts-mining-bcc` | Low risk (no new scope; local logic only) | none | Ranking regressions | Typing a Bcc-only recipient's prefix in To shows the suggestion (demo data) | 1 |
| K2 People API sync and completion | `feature/contacts-people-sync` | Standard (OAuth scope, network, storage) | Console work §6 | Token handling, purge on removal, 7-day token expiry in Testing | With demo contacts, typing a prefix shows a saved contact and an "other contact" in To; without consent, today's list | 2 |
| K3 Contacts panel and rail button | `feature/contacts-panel` | Low risk (UI over K2 data, no new network) | K2 | Rail layout tests (`AccountRailUITests`, `ChatPanelUITests`) | The rail shows Contacts above Chat; a click opens the panel with both sections; search filters; a row click opens compose with the address | 1–2 |

---

## 4. AI through an API

### 4.1 What the code has

Almost everything the owner described already exists. It is off in shipped builds.

- **Switch:**
  - `AIFeatures.isEnabled` (`Support/AIFeatures.swift`) reads Info.plist key `DreaMailAIFeatures`, set from `DREAMAIL_AI_FEATURES`.
  - That setting is empty in `Config/Signing.xcconfig`, so AI is off (DEC-011). Only `Config/Local.xcconfig` turns it on for a local build.
  - With the switch off, `LLMTransport.live` refuses every request.
- **Providers** (`LLMProviderKind`):
  - `anthropic` with an API key;
  - `openAICompatible`;
  - built-in `ollama`;
  - subscription sign-in (Claude, ChatGPT, Grok, Gemini, OpenRouter).
- **Wire codecs and transport:** `AnthropicWire`, `OpenAIWire`, `OpenAIResponses`, `OllamaChatWire`. `LLMClient` streams every provider as `AsyncThrowingStream<LLMEvent>`, with retries, usage and stop reasons.
- **Keys and consent:**
  - Keys are Keychain generic passwords, account `llm.key.<uuid>`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronizable (`Support/Keychain.swift`).
  - Each key is bound to the origin it was saved for.
  - HTTPS is required except on loopback.
  - Unknown hosts need consent; the provider sheet has a "Mail from this Mac will go to …" toggle.
  - Prompts are never logged; token usage goes to the `llmUsage` table.
- **Features:**

  | Feature | Entry point | Task |
  |---|---|---|
  | Ask AI panel (agent with mail tools) | Toolbar sparkles, ⌘K | askAI |
  | Handle with AI | Thread toolbar | handle |
  | Summarize thread | Button in thread; auto only with local Ollama | summaries |
  | **Draft with AI** (closest to "Help me write") | Compose footer AI button with an instructions box | drafts |
  | **Rewrite / Shorten / Change tone** | Compose AI menu | drafts |
  | Suggested reply chips | Reply compose, automatic | triage |
  | AI sort / categories | ⌘K; silent auto-sort (local models only) | triage |
  | MCP server (127.0.0.1) | Settings → AI | — |

- **Compose editor:** `ComposeBodyEditor` wraps `ComposeBodyTextView`, an `NSTextView`.
  - It already draws **grey ghost text after the caret** (`ghostText`).
  - Tab accepts it.
  - Today it is fed only by greeting completion (`Support/GreetingAutocomplete.swift`).
  - This is the hook for inline AI suggestions.
- **Missing:**
  - A Gmail-style prompt bar with Refine and Undo/Redo between versions.
  - AI inline suggestions as you type.
  - Apple's on-device model.
  - A price editor (`LLMPricing.saveOverrides` exists but has no UI).
- **What remains valid in `docs/plans/2026-08-12-ask-mish-byom-design.md`:**
  - All of it is implemented except the price editor.
  - The provider layer, Keychain storage, origin binding, per-task models and the usage log are the base to build on. No new provider code is needed for an Anthropic API key.
  - The difference: reply chips ship in compose, not in the thread.
  - The "Ask Mish" name became "Ask AI".
  - DEC-011 (AI off) supersedes its rollout.

### 4.2 What Anthropic provides

- **Messages API** (https://platform.claude.com/docs/en/api/messages): `POST /v1/messages` with `model`, `max_tokens`, `system`, `messages`, `stop_sequences`, `stream`.
  - The headers `x-api-key` and `anthropic-version` are already implemented in `AnthropicWire`.
- **Streaming** (https://platform.claude.com/docs/en/build-with-claude/streaming):
  - Event order: `message_start`, `content_block_start`, `content_block_delta` (`text_delta`), `content_block_stop`, `message_delta` (stop reason, usage), `message_stop`.
  - `ping` can appear anywhere.
  - Errors can arrive in the stream (`overloaded_error`).
- **Price** (https://platform.claude.com/docs/en/about-claude/pricing):
  - Smallest current model (Haiku class): $0.10 input and $0.50 output per million tokens (prompts up to 100k tokens).
  - Mid model (Sonnet class): $2 / $10.
  - Cache reads cost a tenth of input or less.
  - Estimate for inline suggestions with the smallest model: each request is about 1,500 input and 20 output tokens, so about $0.00016. 300 suggestions a day cost about $0.05 a day.
  - Estimate for "Help me write": about 3,000 in and 400 out, under $0.001 per draft.
- **Rate limits** (https://platform.claude.com/docs/en/api/rate-limits):
  - The lowest paid tier allows 4,000 requests per minute; new organisations may start lower.
  - A 429 carries `retry-after`.
  - There is no free tier; the minimum purchase is $5.
- **Data:**
  - API inputs and outputs are not used for training by default (https://privacy.claude.com/en/articles/7996868-is-my-data-used-for-model-training).
  - Retention: one page says deleted "within 30 days" (https://privacy.claude.com/en/articles/7996866-how-long-do-you-store-my-organization-s-data); another says not retained by default except for some models (https://platform.claude.com/docs/en/manage-claude/api-and-data-retention). The user-facing text should say "up to 30 days".
  - Flagged content may be kept up to 2 years.
  - Zero data retention is per organisation, through sales.
- **Key safety** (https://support.claude.com/en/articles/9767949-api-key-best-practices-keeping-your-keys-safe-and-secure): do not put keys in code or files, set a spend limit, rotate, revoke a leaked key. Keychain storage meets this.
  - Apple's `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly) is stricter than the current `AfterFirstUnlock`.
  - `AfterFirstUnlock` allows background tasks, and AI sort runs in the background, so keep it.
- **Free local alternative:** Apple Foundation Models (https://developer.apple.com/documentation/foundationmodels).
  - On-device, macOS 26+, Apple Intelligence regions only.
  - Suited to "Refine or edit text"; the app must check availability and have a fallback.
  - No data leaves the Mac. It is a candidate for inline suggestions later.

### 4.3 What Gmail does

- **Help me write** (https://support.google.com/mail/answer/13955415):
  - A prompt bar at the bottom of the compose window, or the "Help me write" button. The user types what to write and clicks **Create**.
  - The draft can then be refined with **Formalize**, **Friendly**, **Shorten** or a free instruction. Undo and Redo at the right of the bar switch between versions.
  - It works in new messages, replies and drafts.
  - On mobile: Polish, Elaborate, Recreate, Insert.
  - A **Polish** shortcut appears in drafts of 12+ words, with ⌥H (https://workspaceupdates.googleblog.com/2024/10/polish-shortcut-gmail-web-and-mobile.html).
- **Smart Compose** (https://support.google.com/mail/answer/9116836):
  - Grey suggestions as you type; Tab accepts.
  - Settings → General → "Smart Compose: Writing suggestions on/off", on by default, plus "Smart Compose personalization".
  - Languages: English, Spanish, French, Italian, Portuguese.

### 4.4 Proposal

- **Mapping:** "Help me write" is a restyle of "Draft with AI" plus Rewrite, Shorten and Tone. Inline suggestions are new, on the existing ghost text.
- **Help me write (A2):**
  - Replace the footer AI button and instructions box with Gmail's prompt bar: field, Create, then Refine (Formalize, Friendly, Shorten, free text) and Undo/Redo across versions.
  - Add Polish for 12+ words with ⌥H.
  - Reuse `LLMPrompts.draftNew`/`draftThread` and `InlineEdit`.
  - Disabled when Encrypt is on, as today.
- **Inline suggestions (A3):**
  - After a 400 ms pause at the end of a word, send the text before the caret (capped, for example 2,000 characters), the subject and, in a reply, the quoted message. Ask for at most one short sentence.
  - Show the reply as ghost text; Tab accepts; any other key or a stale caret cancels the request.
  - At most one request in flight. The setting "Writing suggestions" in Settings → AI is **off by default**, because each pause sends text out (Q2).
  - Greeting completion keeps priority.
  - Model: the task's model, normally the smallest Anthropic model. A separate `LLMTask` (`suggest`) lets it differ from drafts.
- **Price editor (A4):** small; shows the usage log in money. Optional.

### 4.5 PRs

| PR | Branch | Tier | Depends on | Risk | UI tests | CI rounds |
|---|---|---|---|---|---|---|
| A1 Turn AI on in shipped builds | `chore/ai-features-on` | Standard (enables network to model providers; DEC-011 change) | Owner's decision Q2 | Every AI path becomes reachable; the earlier findings behind DEC-011 must be re-checked first by the security audit | Settings → AI is visible; with no provider, AI buttons explain how to add one | 1–2 |
| A2 Help me write | `feature/ai-help-me-write` | Standard (sends draft text out) | A1 | Prompt injection from quoted mail (already wrapped as untrusted); no logging of text | Demo fake provider: the prompt bar appears, Create fills the body, Shorten replaces it, Undo restores the first version | 2 |
| A3 Inline suggestions | `feature/ai-inline-suggestions` | Standard (sends text as you type) | A1 | Cost and rate (debounce, single flight), latency, privacy; never with Encrypt on | Demo fake provider: after a pause, grey text appears; Tab accepts it; typing removes it; with the setting off, nothing appears | 2 |
| A4 Price editor | `feature/ai-price-editor` | Low risk | none | — | The editor lists models with editable prices; the usage view shows cost | 1 |

---

## 5. Decisions for the owner

Each question has a recommendation; the owner answers yes or no or picks an option.

- **Q1. Chat remote content (amends DEC-121).** Which of these may Chat show?
  - (a) Images and files from Google's API, fetched with the Chat token.
  - (b) Sender photos from Google's photo hosts.
  - (c) Web link previews fetched from the Mac.

  **Recommendation:** (a) and (b) yes. (c) no for now: Google fetches previews on its servers, while here the Mac would contact every linked site.
- **Q2. AI in shipped builds (amends DEC-011).** Turn AI on, with inline suggestions off by default and no provider configured until the user adds a key?

  **Recommendation:** yes, after the security audit of A1 re-checks the four findings behind DEC-011. Inline suggestions stay off by default even though Gmail has them on. Gmail's run on Google's servers; here every pause would send text to a third party.
- **Q3. Contacts scope and privacy.**
  - (a) Ask for `contacts.readonly` + `contacts.other.readonly` in a separate consent per account, as Chat does?
  - (b) Keep contacts out of AI and MCP, like Calendar and Chat?

  **Recommendation:** yes to both. Do not ask for write access (`contacts`) until editing is wanted.
- **Q4. Workspace directory.** Also ask for `directory.readonly`, so Workspace accounts complete colleagues' addresses as Gmail does?

  **Recommendation:** no for now. It is useful only for Workspace accounts and adds a scope; add it later if a Workspace account needs it.

## 6. Google Cloud console work

Needed only for K2 (contacts). C1 and C4 need nothing new, because `chat.messages.readonly` already covers media download.

1. **APIs & Services → Library:** enable the **People API** in the app's project.
2. **Google Auth Platform → Data Access:** add `https://www.googleapis.com/auth/contacts.readonly` and `https://www.googleapis.com/auth/contacts.other.readonly`. Note the class the console shows (sensitive or not) and send it to the session, because no official page confirmed it. Add `directory.readonly` only if Q4 is yes.
3. **Audience:**
   - If the app stays in "Testing", keep the owner's accounts as test users. Refresh tokens then expire after 7 days for every scope except email and profile (https://developers.google.com/identity/protocols/oauth2), as they already do for Chat and Gmail.
   - Verification is not needed while in Testing or for personal use. A public release would need restricted-scope verification already, because of Gmail and Chat; that includes a yearly security assessment (https://support.google.com/cloud/answer/13464321).
4. **After K2 merges:** connect contacts for each account from the Contacts panel; consent once.
5. **For AI (A1–A3):** nothing in Google. On the Anthropic Console, create an API key, **set a monthly spend limit**, and paste the key in Settings → AI → Model providers.

## 7. Order and trains

- **Train 1:** C2, K1 and A4 (Low risk; independent).
- **Train 2:** C1, C4 and K2 (Standard; after Q1, Q3 and the console work).
- **Train 3:** K3 and A1. A1 waits for Q2.
- **Train 4:** A2 and A3.

C3 waits for Q1(c). About 12–15 CI rounds in all, counting one retry for each Standard PR.

## Owner's decisions (5 December 2026)

1. Chat (changes DEC-121): yes to images and files from Google's API, yes to senders' photos, and yes to web link previews fetched by the Mac.
2. AI in distributed builds (DEC-011): not decided now; the app is still for internal use, far from distribution.
3. Contacts: yes to `contacts.readonly` + `contacts.other.readonly` with a separate per-account consent, and contacts stay out of AI and MCP.
4. `directory.readonly`: no.
5. AI suggestions and rewrites follow the conversation's language and register: they write in the language of the thread (e.g. Italian "Caro/Cara/Cari/Care" with the right gender and number, English "Dear") and match its tone, friendlier or more formal, from the thread and the owner's past messages to the same recipients. This applies to Help me write, in-line suggestions and Rewrite/Shorten/Tone, and needs tests on Italian and English threads in both registers.
