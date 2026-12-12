# Changelog

All notable changes to DreaMail (called MishMail until November 2026) are
documented here. Format loosely follows
[Keep a Changelog](https://keepachangelog.com/); the project is pre-1.0, so
minor versions may still change behavior.

## [Unreleased]

## [0.11.0] - 2026-12-12

- **Insert files using Google Drive, as in Gmail.** The composer has a Drive
  button: pick files from Recent, My Drive or Shared with me (or upload one),
  in a grid with previews or a list, and insert them as Drive links or as
  attachments. When you send a Drive link to someone who can't open the
  file, DreaMail asks whether to share it with them (Viewer, Commenter or
  Editor) or send without giving access. Files over 25 MB are uploaded to
  My Drive and added as links, as Gmail does.

- **Add attachments to Google Drive, as in Gmail.** A message's attachments
  header has "Add to Drive", and each attachment's hover buttons a Drive
  button: the files go to My Drive, then "Organize" moves them to a folder
  (Suggested, Starred, All locations, or search). The first time, DreaMail
  asks for Google Drive access for that account in your browser; in your
  Google Cloud project, enable the Google Drive API and add the `drive`
  scope (see the README).

- **Greeting in the conversation's language and tone.** In a reply, the grey
  greeting is now Italian when the message you answer is Italian ("Ciao Anna, ",
  or "Gentile Anna Bianchi, " when it is formal: "Gentile", "Buongiorno",
  "Cordiali saluti"…), English otherwise. A new Settings switch, "Greeting
  suggestions", turns it off.

## [0.10.0] - 2026-12-11

- **Memory goes back after peaks.** Once DreaMail is quiet again after a big sync or a long conversation, it returns freed memory to macOS, so Activity Monitor no longer keeps showing the peak.

- **Sender logos, as in Gmail.** A brand that publishes BIMI shows its logo
  as the sender's avatar in a conversation, when its mail passes Gmail's
  DMARC check under a strict policy. Gmail fetches logos through Google;
  DreaMail asks the sender's DNS and logo server directly, so Settings →
  Appearance → "Show sender logos" can turn it off, and it stays off while
  remote images are on "Ask each time".

- **Forward as attachment, as in Gmail.** A message's ⋮ menu and
  right-click menu, a conversation's right-click menu and the More (⋮) menu
  of a selection have "Forward as attachment". It opens a new message with
  each original attached as an .eml file, exactly as received: every header,
  part and attachment intact, so an IT or abuse desk can read the original
  headers. One message gets the subject "Fwd: …"; several leave it empty.

- **Diagnostics report.** Settings → Diagnostics shows a redacted report:
  app version, macOS, enabled features, and per account (as an anonymous
  tag, never the address) the sync state, last error, what is waiting and
  why, plus the tail of the diagnostic log. Copy it, save it as a text
  file, or send it in a new message you address yourself; nothing is sent
  automatically.

- **Link destination on hover.** Hovering a link in a message shows a pill
  at the bottom left of the reading pane with the real host in bold and the
  rest of the address dimmed, as the status bar of a browser under Gmail
  web. User info tricks show the real host, look-alike hosts show in
  punycode, and `mailto:` shows the address.

- **Search suggestions as in Gmail.** The search field completes operators
  (`label` → `label:unread`), their values, label names in Gmail's search
  spelling (a nested label by its own name: `collab` → `label:c-collab`)
  and addresses after `from:` / `to:`; the rest shows in grey after the
  caret and Tab takes it. Chips under the field add "Has attachment",
  "Last 7 days" or "From me" to the search. Matching conversations show the
  typed word in bold, the date and a paperclip for attachments; the last
  row reads "All search results for …".

- **Gmail's search syntax in local search.** Search now understands `OR`,
  `{ }`, parentheses, `-` to exclude, `"exact phrases"`, `+word`, `cc:`,
  `bcc:`, `filename:`, `rfc822msgid:`, `older_than:` / `newer_than:`,
  `older:` / `newer:`, `has:userlabels` / `has:nouserlabels`, `in:archive`,
  `in:snoozed`, `is:muted`, `from:me` / `to:me`, and `label:unread`,
  `label:starred` and the other system names. Accents no longer matter
  (`caffe` finds "caffè"). Operators that need data DreaMail does not keep
  (`larger:`, `smaller:`, `size:`, `list:`, `deliveredto:`, `has:drive`,
  `AROUND`…) run on Gmail's own search and show what Gmail returns.

- **README privacy notes corrected.** Calendar free/busy times and calendar
  names reach Ask AI when Calendar is on; deleted mail is overwritten once
  it leaves the local copy, while Trash works as in Gmail.

- **Dark error banners, as in Gmail.** The error banner and the read-only storage strip are dark grey with white text in both themes. The Undo button on the undo toast is filled with the accent chosen in Settings.

- **Reply signature above the quote.** A reply opened again (a draft,
  an undone or scheduled send) starts with the quoted message collapsed
  behind "…", as in Gmail, so its signature shows above the quote instead
  of below it.

- **Safer one-click unsubscribe.** DreaMail sends the one-click unsubscribe
  request only when Gmail reports a valid DKIM signature covering the
  unsubscribe headers (RFC 8058); otherwise Unsubscribe sends the unsubscribe
  e-mail or opens the link in the browser. Messages already downloaded use
  that fallback.

- **Safe limits on what Gmail sends.** A message past generous size limits
  (128 MB response, 1 MB of headers, 5,000 MIME parts, 100 nesting levels,
  all well above Gmail's own) is skipped and counted as not downloaded,
  instead of being decoded whole; the rest of the sync goes on.

## [0.9.2] - 2026-12-10

- **White compose popups, as in Gmail.** In the light theme the address
  suggestions under To, Cc and Bcc and the "From" sender list are solid
  white cards, like the search popup. Dark mode keeps its dark surface.

- **White search suggestions, as in Gmail.** In the light theme the popup
  under the search field (recent searches, contacts, conversations) is a
  solid white card with a shadow, like the other popups. Dark mode keeps
  its dark surface.

## [0.9.1] - 2026-12-10

- **README rewritten.** It follows the website: install from the release zip, updates from the app, the one-time Google setup and the features. The About panel's credit reads "Based on MishMail.", linked to its GitHub page. A "Support DreaMail" section links Patreon and Buy Me a Coffee.

- **Filter messages like this from the list.** The right-click menu of a
  conversation row has "Filter messages like this" after "Find emails from …",
  as the message menu in the reading pane does. Gmail's own list menu does not
  have it.

- **Send + archive has a shortcut.** In a reply, with Settings → General →
  "Send and Archive" on Show, ⌥⌘↩ sends and archives, and the button's
  tooltip names it. With the button hidden the keys do nothing.

- **Personal level indicators as in Gmail.** Mail sent to one of your Gmail
  "Send mail as" addresses now shows › or », also for mail already
  downloaded. With importance markers and indicators both on, the row shows
  one marker after the star, as Gmail web does: the chevrons, filled blue
  when important and grey outline when not.

- **Reply and Forward tooltips.** Under a message, "Reply" and "Forward"
  show their tooltips with the shortcut, as "Reply all" does.

## [0.9.0] - 2026-12-09

- **White menus and side panels, as in Gmail.** In the light theme the label
  picker, the command palette and the snooze picker are solid white cards
  with a shadow and no longer dim the window; the Ask AI, Chat and Contacts
  panels are white. Clicking outside still closes the pickers. Dark mode
  keeps its dark surfaces.

- **Holding Esc no longer closes the reading pane.** Cancelling a dialog
  such as the sidebar label editor with a held Esc used to let the key
  repeat reach the mailbox and hide the reading pane. Repeated Esc presses
  are now ignored there, as in Gmail.

- **Help me schedule.** With Google Calendar connected, "⋮" → "Help me
  schedule" in compose opens a "Meeting with …" window on your week: it
  suggests free times in the next working days, and you can add times by
  clicking free time, remove them, change the length, add guests and show
  a guest's time zone. "Propose N times" puts Gmail's card in the message:
  each time opens Google Calendar with the meeting filled in for the
  recipient, and mail clients without Gmail get the same card, or the
  times as text. Click the card for its toolbar: length, suggested or
  custom dates, "T" to turn it into text, × to remove it (Delete also
  removes a selected card; ⌘Z brings it back), and the pencil to edit the
  times.

- **Compose footer as in Gmail.** Send now sits at the far left and
  Discard at the far right, with the tools and a "⋮" More options menu
  between them. The arrow beside Send opens Gmail's "Schedule send" menu:
  your time zone, Tomorrow morning, Tomorrow afternoon and Monday morning
  with their dates, and "Pick date & time", a month calendar with date and
  time fields that refuses a time in the past.
- **More options in compose.** The "⋮" menu holds the tools that do not
  fit, then Default to full screen, Plain text mode (sends text only, after
  Gmail's warning that formatting will be lost), Print, Spell check, Label
  (labels put on the message once it is sent, scheduled ones included) and
  Templates (your snippets).
- **Send + archive.** Settings → General → "Send and Archive" shows Gmail's
  "Send +" button in replies: it sends the reply and archives the
  conversation. Hidden by default, as in Gmail.

- **Replies and forwards open inside the conversation, as in Gmail.**
  Reply, reply all and forward from an open conversation now dock under
  it in the reading pane, the full conversation view and the compact
  layout. The inline card used to sit too far left, over the thread list,
  where it looked like the floating window, and forwards always floated.
  New mail still opens in the floating window; the pop-out button moves a
  reply out.

- **No more freeze when leaving side by side.** With an inline reply open,
  toggling Focus Conversation, then side by side (⇧⌘↩) and back could hang
  the app for good: the conversation's scroll position was written during
  layout and each write laid it out again.

- **CI: closed train branches are deleted.** A `ci/train-N` branch is
  deleted when its pull request closes; merged pull requests already lose
  their branch through the repository setting.

- **CI: UI smoke tests run in three shards.** Each of the two shards had
  about 24 minutes of tests and one reached the step's 32-minute limit;
  three shards have about 16 minutes each. The per-class durations the
  split uses are measured again from two green runs.

- **"Add label" under the subject.** The button beside the label chips of an
  open conversation now reads "Add label" instead of "Add category".

- **OpenPGP library moved.** The `dreamail-openpgp` package now comes from
  `github.com/dreamail-app/dreamail-openpgp`, pinned at `e008a08`: that
  repository's rewritten `main` holds the same tree and content as the old
  pin (`v0.3.2`). The integration workflow verifies new releases against
  that repository's signing identity.

- **Toolbar at the minimum window size.** With Ask AI and Calendar on, the
  search field now makes room for the reading-pane and focus buttons
  instead of pushing them into the toolbar's overflow menu. The sidebar
  button keeps its 44 pt width on macOS 27.2, which no longer pads toolbar
  buttons.

- **CI: the WindowServer watchdog also starts on a test timeout.** The
  runner's paravirtual-GPU deadlock can begin mid-test: the test then
  "exceeded execution time allowance" and the job ran into its 32-minute
  limit, since the watchdog waited for "does not have a process ID". It
  now checks after a test timeout too.

- The OpenPGP library moves to v0.3.3 (rPGP `pgp` 0.21.1);
  docs/DEPENDENCIES.md has the pin and its checks.
## [0.8.3] - 2026-12-08

- **Ask AI adds events to Google Calendar.** As Gemini in Gmail: ask for an
  event and Ask AI proposes it on a card (title, time, time zone, calendar,
  place, guests); nothing is written until you click "Add to calendar". It
  can also check when you are busy. Needs the Calendar connection with the
  events permission; otherwise Ask AI says what is missing.
- **Ask AI reads attachments.** It can read the text of a conversation's PDF,
  plain-text and HTML attachments (up to 10 files, 10 MB and 30 pages each),
  so a time or place that is only in the attached PDF is found. Images and
  Office files are skipped. The hosted-model notice now says it sends mail
  and attachment text.

- **Column widths are kept across launches.** The widths of the sidebar and
  the message list you drag are saved and set again when the app opens; the
  list used to come back at its minimum width on some screens.

- **Importance markers as in Gmail.** A tag after the star in the list
  (grey outline: not important, blue: important) toggles Important with a
  click; the reading pane shows it by the subject and no longer shows an
  "Important" chip. Settings → Appearance: "Show importance markers" (on) and
  "Show personal level indicators" (off): › for mail sent to you and others,
  » for mail sent only to you.

- **Signature images are not attachments.** An image the message body shows
  through `cid:` (a logo in a signature) is no longer listed as an
  attachment, in the strip, the "N attachments" header or the list paperclip,
  as in Gmail. An inline image the body does not use is still listed. Messages
  already synced lose their paperclip once, at the next launch, without a
  re-fetch.

- **Create event adds guests only to your own messages.** From a message
  you sent (from the account or one of its aliases), the guests are its To
  and Cc recipients; from a message you received there are none. The event
  editor has a small X, "Remove all guests", next to the guest list.

- **The account rail's selection ring no longer shrinks the photo.** Each
  circle has a fixed outer band (42 pt, the rail is 2 pt wider): the photo
  keeps its diameter and nothing moves when an account is selected; only the
  ring gets thicker.

- **Compact sidebar no longer freezes.** The unread count keeps the small
  row's size in a Compact sidebar: in a larger font it made its rows taller,
  and on a non-Retina display scrolling to the end of the sidebar froze the
  app until macOS closed it.
- **The search panel spans the search field.** The results and suggestions
  panel under the field reaches at least the field's right end, as in Gmail:
  in the default 1200-pt window it stopped 17 pt short.

## [0.8.2] - 2026-12-07

- **More room to write.** In the compose window Polish now sits on the same
  row as the "…" quote button, the signature shows as plain text without a
  frame, and the card is taller (580 pt floating, 540 pt inline; in a short
  window the floating card fits the room there is). The message that is sent does not change.

- **Chat: Upload and Schedule send in one click.** The upload button and the
  caret beside Send no longer open a menu with a single item: Upload opens the
  file picker, the caret opens Schedule send.
- **Filter row: "…" when the list is narrow.** The chips above the thread list
  that do not fit move into a "…" menu at the end of the row ("+ Filter"
  first; Categories and the active filters stay longest), instead of being cut.

- **Panels: Ask AI beside Calendar, one shortcut for each panel.** The Ask AI
  button moves from the left toolbar group to its own circle just left of
  Calendar's, at the window's top right (⌥⌘M, unchanged). Contacts gets ⌥⌘P
  (View ▸ Contacts, and in the rail button's tooltip). The View menu lists
  Calendar, Chat, Ask AI and Contacts under fixed names with a checkmark while
  open, so macOS can remap them by name; Settings → Keyboard shortcuts and the
  "?" help list them under "Panels". Tooltips keep showing the default key
  when it is remapped in System Settings.

- **Settings → AI, cleaned up.** A vendor's API key has one place: the
  provider's Edit sheet no longer asks for a key that "API keys" already
  saved ("Key saved in Keychain. Change it under API keys."); a custom
  OpenAI-compatible provider keeps its key field, which says a key is saved
  and that leaving it empty keeps it. "Model prices" and every dollar
  estimate are gone: Usage and Ask AI show token counts only, and your
  provider's console shows the real cost. A new "Use Ollama (local models)"
  switch: off, DreaMail sends nothing to the Ollama URL, the built-in
  "Ollama (local)" row leaves Model providers and every model menu, and no
  task falls back to it. It starts on when Ollama already answers or a task
  is already assigned to it, off otherwise. The MCP port shows its number
  once. "Add provider" no longer makes a second row for a vendor that
  already has one: picking its preset opens the existing row.

- **A reply shows in its conversation as soon as you press Send.** As in
  Gmail, the reading pane and the list row (snippet, time, "me") show it
  during the Undo send window instead of after it. Undo takes it out and
  reopens the draft as before; a send that fails or waits for the network
  takes it out too. Once Gmail has the message it replaces the local copy,
  so it never shows twice.

- **Fixed: older mail in Social and Promotions.** Loading older mail in
  those views failed with "Gmail API error 400 (invalidArgument): Invalid
  label: INBOX,CATEGORY_SOCIAL": several labels now reach Gmail as a
  repeated `labelIds` parameter instead of one comma-joined value.

## [0.8.1] - 2026-12-07

- **Chat: minimize, emoticons and the emoji picker, as Gmail Chat.** A "–"
  button in the Chat panel's header collapses it to a bar with the
  conversation's name and the unread badge; a click on the bar (or on the
  rail's Chat button) brings it back as it was, half-typed draft and scroll
  position included. Text emoticons become emoji once the word ends or on
  sending (":)" → 🙂, ":(" → 🙁, ":D" → 😀, ";)" → 😉, ":P" → 😛, ":O" → 😮,
  "<3" → ❤️, ":'(" → 😢, "XD" → 😆), never inside a word, a link or code;
  one ⌘Z gives the typed text back. The composer's emoji button opens the
  same compact picker as reactions (search and categories) and inserts at the
  caret; the system Character Viewer stays in Edit → Emoji & Symbols.
- **Chat: a conversation on screen is marked read.** Opening the panel onto
  the conversation left open, restoring it from the bar, a message arriving
  while it is shown, or the app coming back to the front now marks it read
  (and clears the rail's badge), as Gmail does; before, only picking it from
  the list did. Never while the panel is closed or minimized, or the app is
  in the background.

- **Signature in dark appearance.** The signature in a new message, and its
  preview in Settings → Signatures, no longer sit on a white box in dark
  appearance: they show on the surface behind them, in the body's text and
  link colours, as Gmail does. In dark, text is light and links blue, as in
  the reading pane; in light the signature's own colours show. The message
  that is sent is unchanged.

- **Compose toolbar as in Gmail.** The bottom bar icons of a new message use the
  normal label colour (they looked disabled), show a round grey background and
  the hand cursor under the pointer, and keep their tooltips. Buttons that do
  not fit in a narrow card (the last one, Quote, was cut off) go into a "…"
  "More options" menu. Settings → Appearance → Compose toolbar: drag a row by
  its handle (or use VoiceOver's Move up / Move down) to reorder the buttons;
  the toolbar follows, and "Reset toolbar order" restores the default. The draft
  status ("Draft saved") moves from the footer to the header, after the title, so
  all buttons fit the default card.

- **A reaction brings the conversation back, as in Gmail.** When someone
  reacts with an emoji to your message, the conversation comes back to the
  Inbox, unread, at the top by the reaction's date, with the reaction as
  its preview, and notifies like new mail. The reaction still shows as a
  chip under the message. Your own reactions do not move a conversation to
  the Inbox.

- **Account label, "Send as" name and color live in Settings → Accounts.**
  They sit at the top of each account's box and apply at once (the text
  on Return or when the field loses focus). Right-clicking an account in
  the rail now offers "Account Settings…", which opens that box; the
  separate "Edit Account Labels…" sheet is gone.

- **Google Contacts says why it is empty.** When a contacts sync fails,
  Settings → Accounts and the empty Contacts panel now show the reason in
  plain words (for example, the People API is not enabled in the Google
  Cloud project, or Contacts access needs to be allowed again) instead of
  "Connected" and "No contacts". The panel shows "Syncing contacts…"
  during the first sync, a failure of saved contacts no longer stops
  "Other contacts", and failures go to the diagnostics log without
  addresses, names or server text.

- **API keys straight from Settings → AI.** The Subscriptions section is
  gone: "Sign in with Claude", "ChatGPT" and "Grok" borrowed other apps'
  sign-ins, and Anthropic serves subscription access only to its own apps,
  so every call failed with HTTP 429. Settings → AI → API keys now has one
  key field per provider (Anthropic, OpenAI, Google Gemini, xAI,
  OpenRouter), with a link to its key page; Save checks the key, keeps it
  in the Keychain and loads the models. OpenRouter can still create a key
  for DreaMail when you sign in. A provider connected through a removed
  sign-in keeps its task choices and asks for an API key. Tasks you never
  assigned now use the provider you added a key for (triage on its fastest
  model) instead of Ollama, and provider errors such as a rate limit read
  as a plain sentence.

- **UI test of the More menu no longer flakes on CI.** When the accessibility
  tree does not list the open menu, the test checks its icons and title
  column from a screenshot instead (test-only change).

## [0.8.0] - 2026-12-06

- **Contacts' faces.** With Google Contacts connected, a contact's Google
  photo now shows in the Contacts panel, beside each of their messages that
  passed DMARC in a conversation, and in Chat when Chat itself gives no
  photo; initials stay for everyone else. Photos are fetched only for people
  on screen, a few at a time, from Google's photo hosts without a token or
  cookies, kept small in the encrypted database, refreshed daily and deleted
  with the contacts.

- **Chat looks like Gmail's Chat.** The compose bar puts the text field first with
  Formatting, Emoji and Upload inside it, and a split Send button (schedule
  caret, then the arrow) outside it to the right, on one
  line, with one icon size and a round tinted background under the pointer.
  A message highlights its row under the pointer, and the floating toolbar's
  buttons get the same round hover. The conversation header has an (i) button that opens the type, member
  count and history setting, and "Open in Google Chat" as an icon button; the
  separate "Space · N members" row is gone.

- **Search suggestions stay in the account you are viewing.** With one
  account selected, the search dropdown (contacts and conversations), the
  From filter and the address fields of a new message (the From account)
  suggest only that account's contacts and mail, as Gmail does. The unified
  view still suggests from every account.

- **Spelling with chosen languages on macOS 27.2.** With two or more
  languages in Settings ▸ Spelling ▸ Check spelling in, a typo in an
  earlier paragraph of a draft could stay unmarked: the paragraphs are now
  checked one after the other.

- **The installed app updates itself from this fork's releases.** Release
  builds made with `DREAMAIL_UPDATE_CHANNEL = bateman/dreamail` in
  `Config/Local.xcconfig` check `bateman/dreamail` once a day; the Debug
  build never does. The updater now refuses a release without `SHA256SUMS`,
  a download over 200 MB and an archive with over 20,000 entries or over
  1 GB unpacked: checked on the zip's directory, then on what extraction
  actually writes, which is stopped past either limit. `make release`
  refuses an app whose update channel is not the repository it publishes
  to, and a signing certificate named with an e-mail address unless
  `ACCEPT_SIGNER_ADDRESS=1` is passed. Installed and
  released builds now include the AI features, OpenPGP, Google Calendar and
  Google Chat; no AI provider or key is built in.

- **About shows which build you run.** The version line now reads e.g.
  "Version 0.7.0 (build 1489 · e4310306, 6 Dec 2026)": the build number is
  the commit count, followed by the commit and its date, set at every
  build. The release version and in-app updates are unchanged.

- **Old invitations in a conversation can no longer be answered.** When the
  organizer moves or cancels an event in a later message, the earlier
  invitation card disables Accept, Decline and Maybe and says "This
  invitation has been updated" or "This event has been cancelled"; the
  latest one stays answerable. Your own reply disables nothing. An
  invitation that names its UID, start, sequence or organizer twice can't
  be answered, and an invitation inside a forwarded message is no longer
  read as the outer message's own.

- **Sync stops on a looping page and ignores bad history ids.** A Gmail
  listing (history, messages or drafts) that sends a page token it already
  sent stops with an error instead of reading forever. A history id from
  Gmail that is not a number, or lower than the one already saved, is not
  stored; the sync goes on from the last change it read.

- **Unsaved draft text survives a crash.** While you write, the text is
  kept in the encrypted database until Gmail confirms the save. If Gmail
  refuses an automatic save (sign-in to renew, rate limit, server error)
  and DreaMail then crashes or is force quit, the draft is in the Outbox
  at the next launch and uploads to Gmail from there. Encrypted drafts are
  unchanged: they stay on this Mac.

- **Searches with `+` find the right mail.** A server search such as
  `from:name+tag@example.com` or `+word` reached Gmail with the `+` read
  as a space; it now reaches Gmail as typed. Page and sync tokens of Gmail
  and Google Contacts that contain `+` are sent intact too.

- **Edit and delete your own Chat messages.** As in Google Chat web, the ⋮
  menu of a message you sent offers Edit (in place, with formatting and
  @mentions; Save, Esc cancels; the message then shows "Edited") and Delete
  (after a confirmation; the message and its cached images, previews and
  files leave this Mac). ↑ in an empty compose field edits your last
  message. Never someone else's message. This needs one more Google
  permission: reconnect Google Chat in Settings → Accounts; until then
  everything else works as before.

- **Schedule send in Chat.** The menu beside Send schedules a Chat message
  for later, with the same presets and typed times as mail. Scheduled
  messages show above the compose field with Edit, Send now and Cancel; an edited message stays scheduled, paused,
  until the edited text is sent or scheduled again. Google Chat has no scheduled send for apps, so this Mac sends them:
  DreaMail must be open. A message more than 10 minutes late (DreaMail was
  closed, the Mac asleep) waits as "Not sent" for Retry instead of going
  out late. Files cannot be scheduled.

- **Faster Chat updates.** With the Chat panel on screen and DreaMail
  frontmost, new messages, edits and reactions in the open conversation
  appear within about 3 seconds (10 in Low Power Mode), up from 10. Each
  update is one request to Google Chat; nothing changes in the background.

- **Send files and images in Google Chat.** The "+" button in the Chat
  compose box uploads files from the Mac; you can also drag files onto it
  or paste an image. Each file shows as a chip with its name, size and
  upload progress, and can be removed before sending. Files up to 200 MB,
  as in Google Chat; if an upload fails, the error shows on its chip and
  your text stays.

- **Chat: text formatting and @mentions.** The Chat panel's compose field
  has Google Chat's "A" format bar (bold, italic, strikethrough, inline
  code, code block, bulleted list, link) and the ⌘B, ⌘I, ⌘⇧X shortcuts;
  the field shows Chat's own markup, which is what is sent. Typing "@"
  lists the conversation's members (and "@all" in spaces), filtered as you
  type; a pick is sent as a real mention.

- **Writing suggestions, as in Gmail's Smart Compose.** Turn on Settings →
  AI → "Writing suggestions" and, when you pause at the end of a word, a
  short continuation appears in grey; Tab or → accepts it, any other key
  hides it. It follows the conversation's language and register and uses
  its own model (by default the provider's fastest one). Off by default,
  because each pause sends the text before the cursor to the model
  provider; never while Encrypt is on. Local builds with AI on only.

- **Help me write, as in Gmail.** The AI button at the bottom of compose
  opens a prompt bar: say what to write and click Create. Refine the result
  (Polish, Formalize, Friendly, Shorten, Elaborate, or your own instruction)
  and step between versions with the arrows; Undo always brings your own
  text back. Polish (⌥H) appears in drafts of 12 words or more. Drafts
  follow the conversation's language and register, including Italian
  greetings such as "Caro/Cara/Cari/Care". It replaces "Draft with AI" and
  the Rewrite/Shorten/Change tone menu. Local builds with AI on only.

- **Link previews in Google Chat.** A message with a web link shows a
  card with the link's site, the page's title, description and image, as
  in Google Chat. To build it the Mac contacts the linked site when the message is
  shown, without cookies and only over HTTPS to public addresses; turn it
  off in Settings → Appearance → Google Chat. Previews are kept in the
  encrypted cache for a week and go with the Chat connection or the
  account.

- **Contacts panel.** A Contacts button in the account rail, above Chat,
  opens a panel with your saved Google contacts (starred first) and
  "Other contacts", with a search field. Clicking a contact starts a new
  message to the address. Without Google Contacts connected the panel offers
  "Connect contacts". Read-only.

- **Sender photos in Google Chat.** Each group of messages starts with the
  sender's round Google photo, and direct messages show it in the list.
  People without a photo keep their initial. Photos are fetched without
  your sign-in, kept in the encrypted cache, refreshed daily, and go with
  the Chat connection or the account.

- **Images and files in Google Chat.** Photos sent in a conversation show
  as thumbnails; click one to see it full size in Quick Look. Other files
  show as a card with their icon, name and type: click to download and
  open them. Google Drive files open in the browser, and GIFs show too.
  Thumbnails are kept in the encrypted cache and go with the message, the
  Chat connection or the account.

- **Address suggestions from Google Contacts.** Settings → Accounts → Google
  Contacts → Connect… gives DreaMail read access to the account's saved
  contacts and "Other contacts" (a separate consent per account). Typing in
  To, Cc or Bcc then suggests them too: saved contacts first, starred ones
  on top, then people from your mail, then other contacts. Without the
  consent suggestions work as before. Contacts are kept in the encrypted
  database, deleted on disconnect or account removal, and never sent to AI
  or MCP.

- **Links in Google Chat.** Google Drive, Meet, Calendar, Chat and Gmail
  links in a message show as a chip with the object's icon and the link;
  click it to open it in the browser. Web addresses typed in a message are
  now clickable links. Nothing is fetched to build them, so a chip shows no
  file title.

- **Edit model prices.** Settings → AI has a "Model prices" section: the
  input and output price per million tokens of each model from your own API
  keys, with Reset to the shipped default. The 30-day usage summary uses
  your prices.

- **Address suggestions include Bcc recipients.** People you only blind-copied
  on mail you sent now show up when you type in To, Cc or Bcc, as in Gmail.

- **Reactions in Google Chat.** Messages in the Chat panel show their
  reactions as chips with counts, your own highlighted; hover a chip to see
  who reacted, click it to add or remove yours. Hover a message for three
  quick reactions (your most used) and a "+" that opens the emoji picker
  with search. A reaction shows at once and goes back, with a notice, if
  Google refuses it. Accounts connected without the reactions permission
  see reactions read-only.

- **Send messages in Google Chat.** The Chat panel's conversations now have
  Google Chat's compose field: "History is on" or "History is off", an emoji
  button and a send arrow. Return sends and Shift+Return starts a new line.
  A message shows at once; if it cannot be sent it stays, marked "Not sent",
  with Retry. Hover a message for Reply, which quotes it (in a named space
  the reply goes in its thread), and for Copy text. Chat now asks for
  permission to send messages and reactions: accounts connected before keep
  reading and are asked to reconnect.

- **React to mail sent from your aliases.** A message sent from one of your
  send-as aliases now takes a reaction, as in Gmail web; the reaction goes
  to the alias and to the message's other recipients. In the emoji grid the
  right-hand column no longer sits under the scroll bar.

- **CI: a pre-push check and a run that stops at the first build failure.**
  `make precheck` (`scripts/precheck.py`) finds on Linux, in seconds, a
  unit test that uses a type its target does not compile, and the source
  rules that unit tests enforce by reading the sources, with the patterns
  read from the tests themselves; it also runs the docs, workflow and
  shared-docs checks. CI runs it too. When "Unit tests & build" fails, CI
  cancels the rest of the run instead of running the UI jobs for another
  25 minutes; "CI result" stays red.

- **Emoji reactions as in Gmail.** The message header's icons show Gmail's
  round grey background on hover. The reaction picker drops its text field:
  a round "+" after the quick reactions opens Gmail's full emoji picker,
  every emoji by category with a search by name, and the one you click is
  sent. Mail sent to one of your aliases, or
  forwarded to your account, now takes a reaction, as in Gmail; only Bcc
  copies and mail sent from one of your aliases do not. A reaction always
  goes to the message's sender as well, and is sent from the address the
  message reached.

- **CI: UI jobs stop at once on the runner's WindowServer deadlock.** When
  WindowServer hangs in the paravirtual GPU driver, no app can start and
  every later UI test failed after ~70 s until the job timed out (30+
  minutes). `.github/scripts/ui-watchdog.sh` now saves WindowServer
  diagnostics at the first "does not have a process ID" and, when the dump
  shows that deadlock, stops the tests with an error that names it.

- **Emoji reactions, compatible with Gmail.** A reaction sent from Gmail now
  shows under the message it answers, grouped by emoji with a count; hover a
  chip to see who reacted. Reaction messages no longer show as messages, and
  they change neither the conversation's place, snippet nor read state. The
  new smiley button between the star and Reply adds one, from the quick
  reactions or the system's emoji picker, with Undo while Undo send lasts.
  As in Gmail, it is disabled (the tooltip says why) for mailing lists, more
  than 20 recipients, Bcc, a different Reply-To and after 20 reactions; also
  on OpenPGP-encrypted or signed mail.

- **Thread rows follow the list's width, as in Gmail.** A narrow list
  (beside the reading pane) shows each conversation on three lines: sender
  and date; subject; snippet and labels, with the star on the right. A wide
  list keeps the single line. Hovering a row puts the actions where the
  paperclip and the date were.

- **Conversation toolbar "More" as in Gmail.** The button is a vertical
  "⋮" without the chevron, the size of its neighbours, and every item of
  its menu has an icon.

- **Custom recurrence, and new events in the Calendar panel as in Gmail
  (behind the Calendar build switch).** The Repeat menu ends with
  "Custom…", which opens Gmail's "Custom recurrence" dialog: every N days,
  weeks, months or years, the days of the week, the day of the month or
  its nth weekday, and an end date or a number of occurrences. The rule
  reads back in the menu in words, and an existing rule opens the dialog
  filled in. A click or a double click on an empty slot now opens the
  editor in the panel, like "+", instead of a popover; its ↗ takes the
  place of "More options". The right-click menu of an event shows its
  icons.

- **The sidebar button is back in its place.** With the sidebar shown it
  sits at the right end of the sidebar's part of the toolbar, against the
  divider; with the sidebar hidden, right after the window buttons. No
  longer beside the list's title.

- **Claude Code sessions push work branches without a prompt.** A
  `PreToolUse` hook (`scripts/claude-allow-branch-push.py`) approves exactly
  `git push [-u] origin <feature|fix|test|chore|docs|refactor>/<name>` and
  `git push [-u] origin ci/train-<n>`, with nothing after the branch name.
  Every other push still goes through the normal permission check. Deny rules
  in `.claude/settings.json` also block pushes to `main`, refspecs with a
  colon or `+`, `--force`, `--delete` and `--mirror`.

- **One sidebar button.** The system sidebar button no longer shows next
  to DreaMail's own in the toolbar; the one left reads "Hide Sidebar
  (⌃⌘S)" / "Show Sidebar (⌃⌘S)" in every layout.
- **Drafts keep an incomplete address, without a banner.** As in Gmail,
  a draft with an entry such as `name@` is saved as it is: no banner names
  it, and the red chip is still there when the draft is reopened, also
  after a relaunch. Send still stops with Gmail's "was not recognized"
  message.

- **Busy / Free, visibility and notifications in the Calendar panel's
  editor (behind the Calendar build switch).** As in Google Calendar in
  Gmail: an event can be marked Free, made Public or Private (the "?"
  opens Google's help on visibility), and given up to five notifications such as
  "30 minutes before" or "1 day before", each with its x. A new event
  starts from its calendar's default notifications. These changes never
  ask to e-mail the guests.

- **Drafts with an incomplete address are saved, as in Gmail.** A
  half-typed address such as `name@` made Gmail refuse the whole draft
  ("Couldn't upload an offline draft: … Invalid To header"), and the
  draft came back to the Outbox at every reconnect. Such an entry is now
  red in compose, the draft is saved to Drafts without it and a banner
  names it; Send keeps the message in compose with Gmail's "was not
  recognized" message. Names with commas, quotes or accents and
  international domains are written so Gmail accepts them, and long
  recipient lists are folded. A draft Gmail still refuses no longer holds
  up the other Outbox drafts, and the banner says which draft it is and
  what to do instead of showing the API error.

- **The Calendar panel's event editor opens inside the panel (behind
  the Calendar build switch).** Creating or editing an event replaces
  the day view with the editor, as Gmail's side panel, with close and
  expand at the top; expand opens the larger editor with what was
  typed. Cancel, Esc and close ask "Discard unsaved changes?" after a
  change, and so does closing the panel or the window over it. The
  panel is now at least 340 pt wide so the editor fits.
  A recurring event can move to another calendar (the whole series),
  change its time zone in Google Calendar's "Event time zone" dialog,
  and change how it repeats; its rule is shown in words ("Weekly on
  Monday, Wednesday, Friday", "Monthly on the first Monday").

- **Sidebar button.** Its tooltip now reads "Hide Sidebar (⌃⌘S)" /
  "Show Sidebar (⌃⌘S)".
- **Tooltips.** Compose's Send button reads "Send (⌘↩)". The OpenPGP key list (details, delete) and
  the search filter chips (back, remove) now have tooltips too.

- **HTML mail without a declared font reads in Arial.** As in Gmail on the
  web, the reading pane now falls back to Arial, Helvetica, sans-serif instead
  of a serif font, tables included. Any font the message sets itself still wins; `<pre>`,
  `<code>` and `<tt>` stay monospace.

- **Sidebar shortcut.** ⌃⌘S hides and shows the sidebar from anywhere in
  the main window, as in Mail and Finder. View ▸ Hide Sidebar / Show
  Sidebar carries it; ← and → work as before.

- **Web and e-mail addresses written as plain text in an HTML message are
  links, as in Gmail.** "Accept or decline: https://…" or "Contact
  someone@example.com" in a publisher's template is now blue, underlined
  and clickable. Links open as every other link in a message does: web
  addresses in the browser, e-mail addresses in a new message. Bare
  `www.` addresses are linked too, in plain-text messages as well.

- **The Calendar event editor's time chips work as Gmail's.** The start and
  end times can be typed ("9:10", "910", "9pm"; Return or leaving the field
  takes the time, text that is not a time puts the old one back) and open a
  short list under the chip, already on the selected time, with the
  length next to each end time. Up, Down, Return and Esc work in the list.
  Times follow the Mac's 12 or 24-hour setting ("08:00").

- **The Calendar panel's event editor looks like Google Calendar's in
  Gmail (behind the Calendar build switch).** A large title, then one
  row per field with an icon: date and times as chips that open a
  month grid or a list of times, All day, the time zone as a link, a
  "Does not repeat" menu for new events, guests, Google Meet, location,
  description and calendar, with a blue Save at the bottom right.
  Guests are chips: Return, a comma or Tab makes one, a pasted list
  makes one each, contacts are suggested as you type, and an address
  that is not valid is shown in red. The event's right-click menu now
  has icons. A Zoom, Teams, Meet or Webex link pasted into the place or
  description gets a "Join with …" button in the event's details, as
  Gmail shows conferences (https links on the service's own domain
  only). A Google Meet link added on Save now shows as soon as
  Google has made it, instead of after the next refresh.

- **Tooltips with shortcuts everywhere.** Every control bound to a
  shortcut shows it on hover, as in Gmail and macOS apps ("Settings (⌘,)",
  "Archive (e)"). Shortcut text comes from the key-binding tables, so a
  rebound key shows up in the tooltip.

- **"This and following events" for recurring events in the Calendar
  panel (behind the Calendar build switch).** As in Google Calendar on
  the web, editing, dragging or deleting an event of a series now offers
  "This and following events" next to "This event" and "All events"
  (not on the series' first event). The series is split: the original
  ends before that event and a new series starts from it with your
  changes; guests are invited to the new series again. If Google refuses
  the second step, the new series is removed again, so the same days
  never end up in two series. Deleted events after the split stay
  deleted.

- **Older mail loads as you scroll, as Gmail.** At the end of the Inbox, a
  label, Sent, All Mail and the other Gmail-backed lists, the next page of
  older conversations (about 50) comes from Gmail, past the sync window,
  and is kept on this Mac like other cached mail until the window changes,
  the account is removed or the mail is deleted on Gmail. The footer reads
  "Loading older messages…", nothing once Gmail has no more, and
  "Offline" without a network (no retry until a sync succeeds). A click
  on the current folder in the sidebar brings the list back to the top and
  checks for new mail, as Gmail.

- **Lists sort on the date they show, as Gmail.** Every list orders,
  groups and pages on the conversation's latest message, the date on the
  row. Your own reply now moves a conversation up in the Inbox, and a row
  dated 10 Sep no longer sits among the 9 Sep ones.

- **Create a calendar event from a message (behind the Calendar build
  switch).** As in Gmail, a message's More menu (⋮) has "Create event"
  when Google Calendar is connected with write access. It opens the
  Calendar panel on the full event editor, filled in with the subject
  (without "Re:" and "Fwd:"), the message's text and its sender, To and
  Cc recipients as guests (never Bcc, never your own addresses), at the
  next full hour. Nothing goes to Google until Save. For an encrypted
  OpenPGP message the description stays empty, so its text never leaves
  the Mac.

- **Label chips in the conversation header work as in Gmail.** Each chip
  has two parts: click the name to search for every conversation with
  that label (the search field shows `label:projects-alpha-beta` for a
  label "Projects/Alpha Beta"; Inbox searches `in:inbox`, Important
  `is:important`, a category `category:updates`), or click the x, which
  darkens on its own under the pointer, to remove the label (with Undo,
  as Gmail). The Inbox
  chip is now shown too; its x archives, with Undo, as `e` does. Keyboard and VoiceOver reach the
  two parts separately. Search also understands `in:inbox`,
  `is:important` and `category:` typed by hand.
- **VoiceOver no longer crashes DreaMail on the "VIA" row.** A message
  that reached you as Bcc, through a list or a forward shows a "VIA" row in
  the reading pane. Reading that row with VoiceOver (or any accessibility
  tool) could make DreaMail quit. VoiceOver now reads the row as
  "Delivered to …", and its text can still be selected.

- **Settings stays above the mail window.** While DreaMail is active, the
  Settings window stays in front of the mail window even after a click on
  the mail, which stays usable. Switching to another app sends Settings
  behind with the rest of DreaMail.

- **New mail notifies again, and each account chooses which mail does, as
  Gmail.** Notifications now appear also while DreaMail is the frontmost
  app: before, macOS dropped every notification posted then. Mail that a
  sync of a single account brings in (after sending, for example) now
  notifies at once instead of staying silent. Settings ▸ Accounts has
  "Mail notifications" for each account: "All new mail" (the default),
  "Important mail only" (Gmail's Important label) or "Off", which also
  removes the account's new-mail notifications already in Notification
  Center.
  Unread counts and the Dock badge do not change. A line under it shows
  whether macOS allows DreaMail's notifications and when the account's
  last mail notification was posted, never what it said.

- **Mark as read as in Gmail, also for new mail in the open
  conversation.** Settings → Appearance → "Mark a conversation as read"
  offers Gmail's choices: Immediately, After 1 second, After 3 seconds
  (the default, as in Gmail; it was 1 second) and Never. New mail that
  arrives in the conversation you are reading is marked read after the
  same delay, but only while DreaMail is in front; otherwise it stays
  unread until you come back to it. "Mark as unread" on the open
  conversation is never undone, in DreaMail or on another device. A conversation that fills the window or
  opens in a centered card is marked read at once.

- **Calendar side panel: clicks as in Gmail, and deletes and edits that
  stick (behind the Calendar build switch).** A click on an event now
  selects it; a double click, or Return or Space, opens its details; a
  right click shows its actions (Open, Edit, Delete, and Yes, No, Maybe
  for an invitation), dimmed where the details dim them. A deleted event
  is deleted even if the panel is closed or the Mac goes to sleep during
  "Event deleted · Undo"; only Undo keeps it. If the delete cannot go
  (offline, refused), the event comes back and the panel says it was not
  deleted. A deleted event no longer flashes back for a moment, and a
  refresh no longer undoes an event just created, edited, moved or
  deleted in the panel (for example an event moved to another calendar
  disappearing until a later refresh).

- **Accepted invitations are added even without DMARC, as Gmail.** Yes or
  Maybe by e-mail now adds the event to the primary calendar also when
  Gmail did not authenticate the sender, as happens to an invitation that
  reached a forwarding address. Every other check stays: the organizer is
  the sender, no series, write access, and no event with that UID, even a
  deleted one, in the primary calendar.

- **Calendar side panel: answer invitations, drag events, recurring events
  (behind the Calendar build switch).** In a build with
  `DREAMAIL_CALENDAR = YES`, an invitation's popover has "Going?" with
  Yes, No and Maybe. The answer goes the way the invitation card in a
  message sends it on the calendar: Google Calendar tells the organizer
  once, and no e-mail goes. The card and the panel show the same answer,
  wherever it was given. Where the card would answer by e-mail instead (a
  copy added from an invitation e-mail, an invitation on a calendar other
  than your primary one), the buttons are dimmed and say why. Drag an
  event to move it within the day, or drag its bottom edge to make it
  longer or shorter, in 15-minute steps; with guests, DreaMail asks
  whether to send update emails, as Google Calendar does. If Google does
  not take the change, the event goes back where it was. Only events
  whose time you may change can be dragged, never offline. VoiceOver
  users have the same as actions: move 15 minutes earlier or later, make
  15 minutes longer or shorter. Recurring events can now be edited,
  deleted, dragged and answered: DreaMail asks "This event" or "All
  events". "All events" changes the series on its own date and keeps
  the changes made to single events; moving a whole series to another
  day, or between all-day and timed, is left to Google Calendar. A
  deleted series also gets "Event deleted · Undo" for ten seconds.
  "This and following events" is not offered yet. No new Google
  permission is asked.

- **Calendar side panel, create, edit and delete (behind the Calendar build
  switch).** In a build with `DREAMAIL_CALENDAR = YES`, click an empty time
  in the panel for a one-hour event, or drag for a span, and fill in the
  title, time, calendar, guests and "Add Google Meet video conferencing";
  "More options" (or the + button) opens the full editor with all-day,
  place, description, colour and the time zone shown. Click an event to
  edit it, move it to another of the account's calendars, or delete it.
  With guests, DreaMail asks as Google Calendar does whether to send
  invitation, update or cancellation emails; colour changes tell nobody.
  On an invitation you only change your colour, or remove it from your
  own calendar without telling the organizer, unless the organizer lets
  guests modify it. Holiday, subscribed and other read-only calendars,
  recurring events (for now) and focus time or out-of-office events say
  why they cannot be changed. If the event changed in Google Calendar
  meanwhile, nothing is overwritten: the panel reads it again and says so.
  A deleted event goes from the panel at once with "Event deleted · Undo";
  Google Calendar is told only when the notice ends, ten seconds later
  (asleep, offline or with the panel closed before then, the event
  stays). When Google cannot be reached mid-save, the panel says it could
  not confirm the change rather than that nothing changed, and a retried
  new event is never made twice. Nothing is changed offline, and nothing
  is queued. A new Meet link shows
  "Meet link pending" until Google has made it. No new Google permission
  is asked.

- **Requires macOS 27 or later.** The deployment target moves from macOS
  14.0 to 27.0, and CI builds and tests every commit on macOS 27 with
  Xcode 27.2 (the `xcode-27` image); the separate advisory Xcode 27 build
  is gone. The in-app updater no longer installs an update that needs a
  newer macOS than the Mac runs: it opens the release page instead.

- **Calendar side panel, your events (behind the Calendar build switch).**
  In a build with `DREAMAIL_CALENDAR = YES`, the panel now shows the
  events of your Google calendars, read-only, in Google's colours (an
  event's own colour when it has one). The unified view merges the shown
  calendars of every account with Calendar connected; one account's view
  shows only that account's. A calendar two accounts can see shows once.
  "Calendars" in the panel's header picks which calendars are shown, per
  account: at first the ones shown in Google Calendar; the choice stays on
  this Mac, is never sent to Google, and is separate from the calendars
  counted for invitation conflicts. Click an event for its time, place,
  "Join with Google Meet", other video links and phone numbers, guests and
  their answers, the description as plain text, and "Open in Google
  Calendar". Your own answer shows on each event: declined struck through,
  not answered outlined, maybe dashed; past events are faded. Calendars
  you can only see as free/busy, and accounts that did not grant event
  access, show grey "Busy" blocks. The panel refreshes when it opens,
  every five minutes or so while it is open and the app is in front, and
  on Refresh; it asks Google for no new permission. Events from a week
  ago to a month ahead are kept in the encrypted database, so the panel
  works offline, read-only, with "Offline · events as of …"; a day
  outside that window says "Not available offline". When Google asks to
  slow down, that account waits and its events stay as they were, with
  "Updated …" in the header. Disconnecting Calendar or removing the
  account deletes its calendars and events at once. Event data never
  reaches Ask AI, MCP tools, search, notifications or logs.

- **The top band keeps its colour with a conversation open.** With a
  conversation filling the window (a window narrower than three panes), the
  window toolbar painted its own background over the first 52 pt of the
  rail's top band, so the strip above the rail and the sidebar toggle showed
  white (dark mode: grey) instead of the rail colour. The toolbar background
  is now hidden in that layout (macOS 15 and later).

- **Calendar side panel, first part (behind the Calendar build switch).**
  In a build with `DREAMAIL_CALENDAR = YES`, a Calendar button sits at the
  window's top-right corner, after the toolbar, and never moves; ⌥⌘K (View
  › Show Calendar) does the same. It opens a day view inside the last column, under the toolbar:
  Today, previous and next day, the date, the all-day events, the hours
  with a red line at the current time, the time zone (for example
  "GMT+01"), and overlapping events side by side. It opens on today,
  scrolled to now. Opening it never changes the layout or the sidebar: with
  three panes its width comes from the list and the reading pane in
  proportion and goes back to them on close; where they cannot spare at
  least 260 pt, or in a window under 900 pt, the panel lies over the
  conversation instead. Its width (260–480 pt, 300 by default) is set by
  dragging its left edge and is kept, as is whether it is open. Calendar
  and Ask AI close each other. Only the demo inbox shows events yet; no
  request reaches Google and no event is stored. The shipped build is
  unchanged: the switch is off there.

- **A seal marks signed messages in the list.** A conversation whose
  latest message has a valid OpenPGP signature from its sender shows a small
  seal next to it, like the padlock of encrypted mail; its tooltip and
  VoiceOver say "Latest message body signed by" and the address. It
  appears once the message has been checked, that is after you open it,
  and goes when the screen locks, the Mac sleeps or keys change, until the
  message is checked again. An unknown key, a bad or expired signature, a
  signature by someone other than the sender, or a sender name that holds
  another address gives no seal; an encrypted message keeps only the
  padlock.

- **OpenPGP: a default for new messages, per account.** Settings →
  OpenPGP keys has "Default for new messages": None (as before), Sign, or
  Sign and encrypt. A new message, reply, reply all or forward opens with
  Sign and Encrypt set from the From account's default, once its address's
  key is known; changing From applies the new account's default, unless
  Sign or Encrypt was already turned on or off by hand in that window. A
  default never turns Encrypt off: once on, only the user turns it off. An
  address without a key gets nothing from the default, so no "Can't sign"
  appears because of it, and nothing already on is turned off. With Sign
  and encrypt, nothing is saved to Gmail or the Outbox, sent, or given to
  suggested replies until the key lookup has decided whether Encrypt comes
  on. Reopened drafts, undone sends and scheduled or
  Outbox messages keep the state they were saved with, and a reply to
  encrypted mail stays encrypted. With Sign and encrypt, a recipient
  without a key still blocks sending until Encrypt is turned off for that
  message. The setting is forgotten when the account is removed.

- **OpenPGP messages read like any other.** The parts that make a message
  signed or encrypted (`signature.asc`, `encrypted.asc`) are no longer
  shown, counted or marked with a paperclip as attachments, whatever the
  check found (Gmail never shows S/MIME's `smime.p7s`); a key or a
  signature attached on its own still is. Messages synced earlier lose them
  at the next sync. A signed or decrypted message now shows its HTML, as
  Gmail does, through the same renderer as other mail; remote images never
  load in an encrypted message or under a valid signature (the signature
  does not cover them), and replies quote the text only. A message
  waiting for your passphrase shows a grey "Encrypted — enter your
  passphrase to read it" lock instead of the red "could not be decrypted".

- **Sent mail's plain-text part is written as Gmail writes it.** Links are
  `label <url>` (the URL alone when the label is the URL), bold and italic
  are `*text*`, and the other Markdown markers (headings, strikethrough,
  inline code) are gone. A quoted or forwarded original is left as it was.
  Drafts keep their formatting.

- **Attachments wrap onto new lines.** Under a message, the attachment
  tiles used to sit in one row that ran off the right edge, so with more than
  a couple of files, or long names, some could not be seen, opened or
  downloaded. As in Gmail on the web, the tiles now have a fixed width, never
  wider than the pane, and wrap onto new lines: every attachment is visible
  and clickable at any count and pane width. A line above them reads "N
  attachments", with a download-all icon on its right (help "Download all";
  it replaces the "Download all (N)" button). Long names are cut at the
  end with an ellipsis; the full name is the tooltip and the accessibility
  label. Preview and download appear on a tile on hover
  and on keyboard focus; a click on the tile still opens the preview. The
  attachments of a decrypted OpenPGP message wrap the same way.

- **An imported secret key signs.** A secret key brought in with "Import
  your secret key…" showed as "Your key" but was never made the key of its
  address, so compose offered no Sign or Encrypt. The import now makes a
  key that can sign the key of each of the account's sending addresses its
  user IDs name, when that address has no key yet or its key can no longer
  sign (expired, revoked, without its secret half, or a type DreaMail does
  not sign with); an address whose key works keeps it. The import
  confirmation says which addresses the key will sign mail from. Keys
  imported before this fix are bound the same way when Settings → OpenPGP
  keys opens or a message is composed from their address, with no need to
  import them again.

- **Compose always opens at the normal size.** Over an empty reading pane
  (a draft opened from the list, or a new message with no conversation
  open, as after switching account) the compose card filled the pane to
  almost the window's height. As in Gmail, every new message and reopened
  draft is now the 500 pt floating card; only Full screen makes it taller.

- **A reopened draft shows its signature once.** A draft saved in Gmail
  web or on the phone came back with its signature as text in the body,
  with `*` around bold lines, and an earlier version could save a stored
  text signature above the rendered one, so both showed. A reopened draft
  now shows its Gmail signature once, rendered, when its HTML carries one
  of the account's Gmail signatures unchanged; a stored signature left as
  text above it goes. A signature of another account is recognised too, so
  choosing or changing the sender replaces it instead of adding a second.
  Text is cut only when it is that signature: anything else the draft
  says after a `--` line stays.

- **Export public key.** Settings → OpenPGP keys has an export button on
  every key row, your own keys and your correspondents' alike. It saves the
  key's public certificate, as stored (user IDs and self-signatures
  included), to an ASCII-armored file named `<address> OpenPGP public
  key.asc`, ready for "Import public key…" in another account or another
  OpenPGP client. Only the stored public certificate is written, never the
  secret key: DreaMail checks that the file is one ASCII-armored public key
  block of that key alone, with nothing before or after it and no secret
  part, and otherwise saves nothing.

- **"Import your secret key…" imports the secret key again.** Settings →
  OpenPGP keys read which import button was used only after the file panel
  had closed, when it was already forgotten, so a secret-key backup went
  through the public import: only its public half was kept, the key was not
  "Your key", nothing reached the Keychain, and the message still said
  "Imported 1 key". The button and the account are now fixed when the
  panel opens, and the confirmation names the account the key goes into. A
  file that holds a secret key is refused by "Import public key…", with a
  pointer to the right button. An import reports success only when the
  account's key list shows the key (as "Your key" for a secret key). A key
  listed with a secret half that this Mac's Keychain no longer holds shows
  "Secret key missing on this Mac"; importing the backup with "Import your
  secret key…" restores it. The import status line clears when you delete
  a key, switch account or start another import.

- **Send stays on a new message with a tall signature; Full screen.** In
  the floating compose card (500 pt high), a rendered Gmail signature with
  many lines pushed the bottom bar (attach, formatting, Snippets, trash,
  Send) below the card's edge, where it was cut off. The signature now
  shares the room with the text, down to about three lines, and scrolls
  inside; whatever does not fit between the header and the bar (Cc and Bcc,
  panels, notices) is cut there instead of the bar. As in Gmail, a new message's
  header now has Full screen between Minimize and Close: the card takes
  the window's height, and the same button brings it back.

- **UI tests and the demo can no longer wipe the Debug app's data.**
  `make ui-test` (local and CI) builds the app under test as
  `io.github.bateman.DreaMail.uitest`, with its own sandbox container, and
  clears only that app's settings. Before, a local run shared the Debug
  app's identity and reset its settings, OAuth client ID included, so the
  Debug app could no longer refresh its tokens. A UI test run any other way
  (Xcode's Cmd+U, a plain `xcodebuild test`) now quits the app at launch
  instead. The demo inbox (`make demo`) and UI tests no longer run the
  launch cleanup of removed accounts: over the fictional mailbox it could
  delete the Debug app's OpenPGP secret keys, sign-ins and attachment
  copies, and it rewrote the saved account order.

- **Signed and encrypted mail arrives intact** (behind the build switch):
  Gmail's API rewrote OpenPGP messages before delivering them (the recipient
  got `multipart/mixed` with `signature.asc` as a plain attachment, and the
  signature no longer verified), while the Sent copy stayed intact. Messages
  with Sign or Encrypt on now go through Gmail's SMTP server (TLS on port
  465, OAuth), which delivers the bytes as they are, on every path: immediate,
  Undo send, scheduled and offline. Every other message still uses the API.
  SMTP needs Google's full-mail permission (`https://mail.google.com/`),
  asked for separately and only for an account that sends OpenPGP mail: at
  its first signed or encrypted send, or from Settings → OpenPGP keys
  (Allow… / Remove). Without it nothing is signed or sent, and the window
  says why. A temporary refusal from Gmail, or a connection that breaks
  while the message is handed over, keeps it in Scheduled; it is sent again
  only once Sent shows it did not arrive. Sign with Bcc recipients is now refused like Encrypt:
  over SMTP the Bcc line would reach everyone. Your own Google Cloud project
  must list the new scope (README). DEC-104.

- **OpenPGP badge next to the sender** (behind the build switch): the
  signed, "can't verify", warning and error badges sit right after the
  sender's name, as Gmail's verified-sender check, in a fixed square, so the
  date and the header buttons keep their place; shown on collapsed and open
  messages. With a badge the sender's address is always shown next to the
  name (the signature vouches for the address, not the name), and check,
  seal or padlock symbols at the end of a sender's name are dropped from
  the message header. A
  two-part `multipart/signed` message with an OpenPGP signature part but no
  usable `protocol` parameter now says "Can't verify the signature" instead
  of showing only `signature.asc`.
- **Meeting link kept on imported invitations.** "Add to Calendar", and
  the import after an e-mail answer, now carry the invitation's
  description (meeting ID, passcode, dial-in) and its online-meeting link
  into Google Calendar, as Gmail does. The link comes from the Teams or
  Outlook properties, Google Meet's, or a Teams/Zoom/Meet/Webex/… link in
  the `URL` property, the location or the description; only plain https
  links are kept. When the location has
  no link, the link is added after its text (a Teams invitation reads
  "Microsoft Teams Meeting https://…"), and to the description when that
  lacks it. A Google Meet link becomes the event's Meet conference (Join
  button) instead; if Google refuses it, the event is imported without it
  and the link goes in the location. The description is sent as text:
  control and invisible characters dropped, markup escaped (Outlook's
  `text<https://…>` links become `text https://…`), at most 8,000
  characters.

- **Unsubscribe from the link in the message, as Gmail does.** Bulk mail
  (`Precedence: bulk`/`list`, or in Promotions, Updates, Social or Forums)
  that arrives without a usable `List-Unsubscribe` header, for example
  through iCloud Hide My Email, which removes it, now shows Unsubscribe
  when its HTML has exactly one unsubscribe link. `Precedence` counts only
  when the sender passes Gmail's DMARC check. The link opens in the browser
  after a confirmation that names its domain, says it comes from the
  message and was not checked, and warns when it is not on the sender's
  domain; never a one-click request or an email. Only HTTPS links without
  credentials or IP addresses count. As in Gmail, Unsubscribe no longer
  shows in Spam. The `Precedence`
  header is now stored (migration v78) and filled in when an older message
  is opened.

- **Sidebar view remembered per account.** Switching accounts no longer
  carries one account's folder, label or view to the other: each account
  comes back to the view it was last on (Inbox the first time, or when that
  label or view is gone), and "All accounts" keeps its own. Kept in memory
  only, like the view itself; a removed account, label or view leaves
  it. A renamed label or view comes back under its new name. A search in
  progress now stays across every account switch (it was cleared when the
  switch left another account's label).

- **OpenPGP key list without repeats** (behind the build switch): in
  Settings → OpenPGP keys a key's name and address appear once, in the row
  title. "For …" names only sending addresses the title does not show (an
  alias, for example); the details no longer list the user IDs again; the
  "nobody has verified them" note is dropped only for keys generated here
  (a secret key with a sending address). User IDs also show zero-width and
  other invisible format characters as visible escapes. The import
  confirmation is unchanged.

- **OpenPGP key types** (behind the build switch): Settings → OpenPGP keys
  shows each key's algorithms and version (e.g. "Ed25519 / X25519 · v6")
  in its details, in the import confirmation and after generation, as the
  OpenPGP library states them. "Generate key…" offers the key types the
  library lists: "Ed25519 / X25519 (recommended)", the default, and
  "NIST P-256". Both make v6 keys; the outbound policy is unchanged.
- The OpenPGP library moves to v0.3.2 (rPGP `pgp` 0.21.1);
  docs/DEPENDENCIES.md has the pin and its checks.
- **OpenPGP sending groundwork** (not visible yet, behind the build
  switch): dreamail-openpgp 0.3.0 integrated (#137); a builder for RFC 3156
  signed and encrypted messages (#138); the outbound engine API: key
  generation, signing and encryption (#139); a padlock in the list for
  encrypted messages (#140); key generation with mandatory backup (#141); a notice for keys that
  can't sign or receive encrypted mail (#142); Sign in the compose window
  (#143); attachments inside a decrypted message (#144); Encrypt in the
  compose window (#145); encrypted drafts saved on this Mac only (#146); reply to and
  forward of an encrypted message (#147); a size check for signed and
  encrypted messages, against Gmail's 35 MB limit (#151). Plan and decisions:
  `docs/openpgp-integration-analysis.md` (#136).

- The OpenPGP library moves to v0.3.0 (rPGP `pgp` 0.21.1);
  docs/DEPENDENCIES.md has the pin and its checks.
- **Label text in Gmail's colour.** Label chips now draw the text colour the
  label has in Gmail, as Gmail does (white on teal stays white), instead of
  switching to black or white for contrast. (#135)

- **Labels with an old Gmail colour.** Gmail refuses any change to a label
  whose colour is no longer in its palette; the app now says so and asks
  to choose a new colour first, instead of showing the raw API error. The
  "Add custom color" preview shows exactly the chosen background and text
  colours. (#134)

- **One answer to an invitation.** With Google Calendar connected, an
  answer to an event already in your calendar goes only to the calendar and
  Google tells the organizer; otherwise only the e-mail reply goes. A clear
  message when the Calendar API is not enabled. (#157)

- **Accepting adds the event, as Gmail.** Yes or Maybe on an invitation
  that is not in Google Calendar sends the e-mail reply and then adds the
  event to the primary calendar with that answer, when Gmail authenticated
  the sender; the organizer still gets only the e-mail. A later answer
  updates that event quietly. If adding fails, the reply stands and a note
  says why.
  "Add to Calendar" no longer fails with error 400 when the invitation
  reached an alias or a forwarded address: the guest is now the account's
  Google address.

- **Mute and snooze work on this Mac.** Gmail's API supports neither, so
  `m` archives the conversation and DreaMail keeps later replies out of the
  Inbox, as Gmail does; snooze no longer pretends to sync with Gmail and says
  it works on this Mac only. (#156)

- **Unsubscribe that doesn't give up.** When a mailing list refuses the
  one-click request, DreaMail sends the unsubscribe email or opens the
  list's unsubscribe page in the browser, and says which. (#154)

- **More Gmail shortcuts.** In compose: ⌘U underline, ⌘⇧7 numbered list,
  ⌘] / ⌘[ indent and outdent, ⌘\ remove formatting. `g c` and `g k` open
  Google Contacts and Google Tasks in the browser. (#153)

- **A hidden reading pane stays hidden.** With the pane hidden, opening a
  conversation shows it full window, as Gmail's "No split" does; going back
  returns to the list, and the pane reopens only with its button or ⌥⌘0. (#149)

- **Builds survive a new OpenPGP library pin.** `make` clears only the
  stale Swift module cache when the DreaMailRPGP pin changes, instead of
  failing on the old header until `make clean`. (#148)

- **Search field and pane buttons, redone.** #130 was reverted because the
  field never showed on some Macs. #133 redoes it: the field's and the
  column's edges are compared in screen coordinates and a hidden field is
  measured again, so it no longer stays hidden; the reading pane's buttons
  sit at the start of the reading pane and follow its divider. (#133)

- **Gmail parity batch.** The move-to-Trash action is called "Delete"
  everywhere (the folder stays "Trash"). Starring a conversation stars
  only its latest message, as Gmail does; unstarring clears them all. The
  undo toast stays 10 seconds. "Find emails from" and local search treat
  `_`, `%` and `*` in addresses as plain characters. CI keeps the test
  results and crash reports of failed UI runs for 7 days. (#132)

- **The search field fits its column.** With the reading pane open the
  top-bar search field shrinks with the list column and never crosses into
  the reading pane (it hides when there is no room). With the pane closed
  the "Show reading pane" and "Open conversation full window" buttons move
  to the right end of the window and the field stays right after the view
  title. (#130)

- **Label colours as in Gmail.** "Label color" offers Gmail's 30
  background/text pairs, each shown as a circle with an "a" in the text
  colour, plus "Add custom color" (pick background and text separately,
  with a live preview of the label) and "Remove color". (#131)

- **Print a message, and the message menu in Gmail's groups.** The "⋮"
  menu of an open message is grouped like Gmail's, with Gmail's wording
  ("Reply all", "Delete", "Mark as unread"). The new "Print" prints that
  message (header and body) through the macOS print panel, with the
  subject as the document name; blocked remote images stay blocked. The
  app now has the sandbox print entitlement. (#129)

- **CI: UI tests use fewer macOS runner minutes.** UI-test waits return at
  once when the element is already there, UI jobs restore the unit-test
  job's build cache (read-only), and the suite runs in two balanced shards
  instead of three: about 30 runner minutes per UI run instead of about 40,
  with the same wall-clock time. The UI-test target is now built with
  warnings as errors. (#128)

- **The label colour sheet is Gmail's.** It shows Gmail's colour grid and
  "Remove color", nothing else. Mac-only label colours are gone: a label
  that had one shows its Gmail colour again (the stored value is kept but
  no longer used). (#127)

- **Menus show their icons; one search field beside the view title.** The
  right-click menu of a conversation and the "⋮" menu of an open message
  now draw an icon next to every item. The top-bar search field is a
  single rounded field (no second border around it) and stays right after
  the view title whether or not a conversation is open; the results panel
  opens under it. The collapsed sidebar no longer shows a search icon
  (`/` still focuses the field). (#126)

- **New OpenPGP library releases are integrated by a manual workflow.**
  *Integrate dreamail-openpgp* (Actions, run by hand) moves the app to the
  newest release of the library, or to the one given, and refuses
  downgrades. It first needs the whole CI, UI tests included, green on
  `main`. It then checks the release:
  - the checksum in the library's `Package.swift`, the release's `.sha256`
    and the downloaded zip agree;
  - the zip's build provenance attestation was signed by the library's
    Release workflow on its `main`, from the release's tag commit.

  It updates `project.yml`, `docs/DEPENDENCIES.md` and this file, and runs
  the whole CI again with only the pin changed. If CI is green, the pull
  request is merged. If it is red, it stays a draft. It always waits for a
  person when the library's packaging, build or release pipeline changed,
  or when its accepted advisories did. On the library's side, new rPGP
  releases are now picked up every week (once they are 7 days old),
  tested, released and attested by its own workflows.
- **The app is now DreaMail.** The fork formerly called MishMail has a new
  name and new identifiers: `/Applications/DreaMail.app`, bundle identifier
  `io.github.bateman.DreaMail` (Debug: `io.github.bateman.DreaMail.debug`),
  `dreamail://` links, `DREAMAIL_…` build switches and environment
  variables, and "Ask AI" for the assistant (still off by default). macOS
  treats it as a new app, and nothing is migrated. If you used a MishMail
  build of this fork: install DreaMail (`make install`), paste your Google
  client ID and secret again, sign in to each account and let it resync;
  set the default mail app, notifications and signatures again; rename the
  `MISHMAIL_…` switches in `Config/Local.xcconfig` to `DREAMAIL_…`. The old
  data stays until you delete it by hand: the app at
  `/Applications/MishMail.app`, the containers
  `~/Library/Containers/io.github.bateman.MishMail` and
  `~/Library/Containers/io.github.bateman.MishMail.debug`, the log
  `~/Library/Logs/MishMailRelauncher.log` (and, if you used them,
  `/tmp/mishmail-summarize.log`, `.err` and `~/.config/mishmail`), and the
  Keychain items of the
  services `io.github.bateman.MishMail`, `io.github.bateman.MishMail.debug`
  and their `.openpgp` variants (commands in the README, "Coming from a
  MishMail install of this fork"). The old Google refresh tokens are not
  revoked: they stay valid until they expire or you remove the app at
  myaccount.google.com/permissions. The About panel no longer has a "Support"
  link; it credits MishMail by Ron Boger, which DreaMail is derived from.
  Nothing changes in Google Cloud Console. The OpenPGP library moves to
  v0.2.0, which only renames it (`DreaMailRPGP`); its behaviour is that of
  v0.1.1.

- **More newsletter images load.** With remote images allowed, images
  addressed with `http://` or `//host/…` are now requested over https, as
  Gmail does. An image that still fails shows its alternative text in small
  type, when it has one, instead of leaving an empty space.

- **Fixed: a closed parent label kept showing the open sublabel.** Closing
  a parent label now hides everything under it, as in Gmail; "Less" still
  keeps the open view visible.

- **OpenPGP (off by default).** Signature check and decryption of PGP/MIME
  and cleartext-signed mail, with an indicator in the message header, and
  Settings → OpenPGP keys, behind the `DREAMAIL_PGP` build switch (empty by
  default). Public keys in the encrypted database, secret keys in the
  Keychain. A key is stored only after a confirmation that shows its
  fingerprint and every address it claims. The rPGP-based library from
  `dreamail-openpgp` is now linked into the app also when the switch is off;
  with the switch off nothing reaches it and nothing is shown. Mail encrypted by
  GnuPG 2.4 with its default settings is decrypted too (library v0.1.1).

- **Sidebar like Gmail.** System views in Gmail's order with Important, a
  "More" row (Scheduled, Reminders, Promotions, Social, Spam), and your labels as a
  tree with colours, unread counts and Gmail's show/hide setting. "+" next to
  Labels creates a label, also nested. Outbox and Reminders stay visible when
  they hold something. Spam shows what this Mac has: spam received since the
  account was added; older spam stays on Gmail. The all-labels view moved to
  Go ▸ Labels (`g l`). Switching account while a label is open goes to the
  Inbox.

- **The window reopens as you left it.** At launch the main window comes back
  with the size and position it had when it was closed.

- **Account rail.** An always-visible strip left of the sidebar shows one
  avatar per account with its unread count, "All accounts" when there are
  several, "+" to add an account, and Settings at the bottom. It replaces the
  account switcher and the Settings row in the sidebar; ⌘1…⌘9 work as before.
  A window narrower than 1144 pt now uses the compact layout. The rail is
  a narrow 64 pt strip under a band of the same colour that runs along the
  top, from the window's left edge over the close, minimise and zoom buttons
  to the right edge of the sidebar, so the window buttons sit fully on it
  without a wide rail. "All accounts" has a thin grey ring while it is not
  selected, and Settings → Appearance can hide the "+" (accounts can always
  be added in Settings → Accounts).

- **Label picker like Gmail.** Enter applies the highlighted label and
  closes the picker; Space ticks or unticks a label and keeps the picker
  open, like a click; Esc closes it. "Create new" at the bottom creates a
  label without leaving the picker.

- **A remote image that fails to load is hidden.** With remote images allowed,
  a failed image without alternative text now shows nothing, as in Gmail,
  instead of a blue "?" icon. Images with alternative text are unchanged.

- **Mail appears while the first sync runs.** After adding an account (or
  widening "Keep mail from") conversations show up as they are downloaded,
  the Inbox and the newest first, and can be opened, archived, starred,
  labelled or deleted at once; before, the list stayed empty until the whole
  period had been downloaded, and anything done during the download was
  undone. A sync cut short (quit, no network) resumes where it stopped and
  keeps what you did meanwhile. Old mail downloaded this way does not post
  notifications. "Connecting…" now ends as soon as the account is saved, and
  while DreaMail waits for the browser there is a Cancel.

- **Escape closes every dialog, and shortcuts stay out of the way.** While a
  sheet or an alert is open (new label, Organize Labels, filters,
  signatures, the label menu's dialogs) the keys go to it: Escape closes it,
  and the mail shortcuts no longer act on the window behind. With compose's
  "Discard" confirmation open, Escape now cancels the confirmation.

- **Categories without a sub-menu.** Under "More", Promotions and Social are
  plain rows just above Spam; the "Categories" group is gone.

- **The open conversation and mailbox keep their colour.** On macOS 26 the
  selected row in the list and in the sidebar stays in the accent colour
  when you click elsewhere or the window is inactive, as in Gmail: the
  colour means "this is open", not "this list has focus" (it used to turn
  a heavy grey). In the sidebar, in Settings and in the collapsed icon
  strip the selection is a square band like the one of the message list,
  reaching the list's edge, the same with and without focus; the sidebar
  shows no scroll bar. On macOS 14 and 15 the system's selection stays. Also: the
  "+" next to Labels is larger and neutral, the label "⋮" is vertical and
  neutral (not accent blue), the hover actions on a conversation row have
  a little more space between them, and the "Defaults" table in Settings →
  Signatures is aligned.

- **A hidden sidebar becomes a strip of icons.** Hiding the sidebar no
  longer removes it: it shrinks to a narrow strip next to the account rail
  with the icons of Search and of your mailboxes (in your order) down to
  "More", as in Gmail's collapsed navigation. Click an icon to open that
  mailbox; the unread count is in the tooltip; Search reopens the sidebar
  with the search field active; "More" shows the mailboxes under it. Labels
  and saved views are in the full sidebar only. Narrow windows and the
  full-window conversation behave as before.

- **Reorder the sidebar; a closed "More" hides everything under it.** Drag
  the system views (Inbox, Starred, Sent, Promotions, Reminders...) to
  reorder them, also across the "More" row: drop one above "More" to keep
  it always listed, below to tuck it away. The order is kept per account
  (the all-accounts view has its own); "Reset Sidebar Order" (View menu, or
  right-click a view) restores Gmail's. With "More" closed nothing under it
  is listed, the open view included; the same holds for the labels' "More".
  Reminders is still listed above "More" while something has a reminder.

- **List and sidebar density.** Settings → Appearance has "List density"
  and "Sidebar density", each Comfortable (as before) or Compact. Compact
  trims the space above and below each row (a conversation row is 8 pt
  shorter, a sidebar row about 7 pt shorter); fonts, icons and the section
  headers ("Today", "Yesterday"...) keep their size.

- **Snooze understands English day and month names on any Mac.** With the
  Mac set to another language, "fri", "sat", "sep 5" gave no suggestion.
  English names now always work, and those of the Mac's language still do
  ("ven", "set 12", also without accents: "venerdi"); suggestions are
  titled in English. "mar 5" on an Italian Mac offers March 5 first.

- **New mail in a conversation you had deleted shows up again.** A
  conversation counted as deleted as soon as one of its messages was in the
  Trash, so a reply arriving later stayed hidden there, missing from Inbox
  and All Mail. As in Gmail, a conversation is in the Trash only when all
  its messages are; new mail brings it back with the new message only: the
  messages you deleted stay out of the conversation, of search and of the
  counts. Conversations hidden this way come back at the first sync after
  updating.

- **The Trash shows deleted messages of conversations that are still
  alive.** As in Gmail, the Trash (and `in:trash`) also lists a conversation
  when only some of its messages are deleted; opened from there it shows
  just those messages. "Move to" from the Trash restores only them and
  leaves the rest of the conversation alone; the other commands are off
  for such a row. Undo after moving a conversation to the Trash brings back
  what that action deleted, never the messages you had deleted before. If
  Gmail refuses a restore, the message goes back to the Trash here too and
  an error says so.

- **A message that could not be downloaded is tried again.** When the
  download of a single message failed during a sync, the sync moved on and
  the message never arrived (a conversation could show an older time than
  Gmail, its latest message missing). Such messages are now remembered and
  retried on later syncs; if some still cannot be downloaded, the sync
  indicator and Settings → Accounts say how many.

- **The sync indicator tells the truth.** The "last synced" time in the
  toolbar and in Settings → Accounts is refreshed as time passes (it could
  read "now" for hours) and says "Sync failed · last synced …" when the
  last pass of an account failed.

- **Labels in the sidebar as in Gmail: whole families, Gmail's order.** A
  label and its sublabels always stay together, nested: the whole family is
  listed above the labels' "More" or below it, following the top-level
  label's setting in Gmail (a "show if unread" family shows up when any of
  its labels has unread mail). No label appears twice and none is shown as
  "parent/child". Labels are in Gmail's order (symbols and emoji first,
  upper and lower case mixed) unless you reordered them in Organize Labels.
  Every order stored by earlier versions is dropped once, when you update
  (an older version stored one for all labels on any drag, so it could not
  be told from a deliberate one): reorder again if you had done so on
  purpose. Dragging a label in Organize Labels now fixes the order of its
  own group only, and "Use Gmail's Order" there goes back to Gmail's. A
  label deleted on Gmail leaves nothing behind on this Mac.

- **Label colours.** A label without a colour is drawn as an outline only,
  so any filled tag has a colour (a dark grey one no longer looks like "no
  colour"). For labels that Gmail's label list returns without a colour,
  the label is read again in full, since the list is not guaranteed to
  carry colours.

- **Fixed: two colours behind the sidebar button in light appearance.**
  With the sidebar reduced to the icon strip, the band at the top of the
  window was grey above the account bar and the strip and white above the
  message list, and the seam ran behind the sidebar button. In light
  appearance, with the sidebar reduced, the whole top bar now has the grey
  of the account bar, from the window buttons to the right edge, as dark
  appearance looks; it stays grey when a conversation fills the window.
  Dark appearance and the open sidebar are unchanged.

- **The unified inbox can be switched off.** Settings → Appearance →
  "Show unified inbox (All accounts)", on by default. Off, the "All
  accounts" button leaves the account bar, ⌘1, ⌘2… select the accounts in
  order, and the app opens on the first account instead of the unified
  view. Saved views that cover all accounts are hidden while it is off and
  come back when it is on again (a view created with the unified inbox on
  covers all accounts, also when you had a single account); a view you
  create while it is off belongs to the account on screen. Unread badges,
  the Dock badge and notifications do not change.

- **Fixed: mail in Gmail's Promotions and Social categories was missing
  from the Inbox.** The Inbox hid those two categories by default, so new
  mail that Gmail shows in the Inbox could be found only under "Social",
  "Promotions" or All Mail, and it was left out of the Inbox unread count,
  the Dock badge, the account badges and new-mail notifications. The Inbox
  now lists every conversation that has the Inbox label, whatever its
  category, and counts and notifies the same conversations. Nothing was
  ever archived or changed on Gmail. A category filter you turn on
  yourself (the Labels / Filter chips) still hides that category, except
  starred conversations; turning it off again does not notify old mail as
  new. If you had stored an Inbox filter hiding Promotions or Social, it is
  cleared once when you update (it cannot be told from the old default):
  set it again if you want it. Saved views keep the filters they were
  saved with, so a view saved from the Inbox with an earlier version still
  hides the two categories until you save it again. Expect more
  notifications: promotional mail in the Inbox now notifies too.

- **The search field is in the top bar.** It moved from the sidebar to the
  bar at the top of the message list, to the right of the view's icon and
  name, and narrows with the list when there is less room. It works as
  before: click it or press `/`, Esc leaves it, and the results panel
  opens under it. With the sidebar reduced to icons, its Search button now
  puts the cursor in that field instead of reopening the sidebar. The
  "»" button at the right of the reading pane's bar is gone: it did the
  same as the button that shows and hides the reading pane.
- **Actions on a single message, as in Gmail.** Every open message in a
  conversation now has, after its date: Star, Reply, Reply all (when it
  differs from Reply) and a More (⋮) menu with Reply, Reply to all,
  Forward, Filter messages like this, Delete this message, Block sender,
  Report spam, Show original, Download message and Mark unread from here.
  The star is on that message only. "Delete this message" moves only that
  message to the Trash: the conversation stays where it is while another
  message remains, shows "1 deleted message in this conversation", and the
  deletion can be undone. An open message is closed from its date.
  Not included: Print, Add sender to Contacts, Report phishing, Translate.
- **A conversation with starred messages opens on them.** The newest
  starred message is open and in view, together with the newest message
  and the unread ones (five at most); unread mail newer than the star
  comes first. Without stars a conversation opens as before.
- **Fixed: two rows highlighted in the sidebar.** After some changes of
  view (for example from a row under "More", or with a keyboard jump), the
  sidebar could show the highlight on two rows, the new view and the one
  left behind. Only the row of the view on screen is highlighted now.
- **More actions in the selection bar.** With several conversations
  ticked, the bar now also offers, in Gmail's order: Archive or Move to
  inbox, Report spam (Not spam in the Spam view), Trash, Read/Unread,
  Snooze, Move to…, Label as… and Star. In a narrow list the last ones
  move under a "More" (⋮) button.
- **"Label as…" works on several conversations.** Opened from the bar,
  from the right-click menu on ticked rows or with `l`, it shows a tick for
  a label all of them have and a dash for a label only some have; a click
  adds the label to all, or removes it when all had it. The change can be
  undone. Conversations of another account are left out, with a notice.
- **The selection bar shows icons.** With several conversations ticked,
  the bar above the list now has icon buttons for Archive, Trash, Star and
  Read/Unread, as in Gmail, instead of text. Each has a tooltip with its
  name and shortcut. The Star and Read icons show what the click will do
  for the ticked conversations, and a button that would do nothing is
  greyed out. The Trash icon is no longer red.
- **Promotions and Social can be turned off per account.** Settings →
  Accounts has a new switch for each account, "Show Promotions and
  Social", on by default. Off, that account has no Promotions and Social
  rows in the sidebar, no such choices in the filters and no such chip on
  a conversation. No mail is hidden: everything stays in the Inbox, in
  All Mail, in search, in the counts and in notifications. In "All
  accounts" the two rows are shown while at least one account has them
  on, and list only those accounts' mail. Saved views are not changed.
- **Move to inbox.** A conversation that is not in the Inbox (archived,
  or reached from a label, All Mail or a search) can be moved back, as in
  Gmail: "Move to inbox" takes the place of Archive in the conversation
  toolbar, on the row (hover button, swipe, right-click menu), in the
  Message menu and in the command palette. "Move to…" lists Inbox first,
  and typing "inbox" in "Label as…" offers the move instead of creating a
  label with that name. The move ends a snooze, unmutes the conversation
  and can be undone. There is no default key, as in Gmail; one can be set
  in Settings.
- **The right-click menu on a conversation follows Gmail's.** Same order,
  groups and wording, with an icon on every item: Reply, Reply all,
  Forward; Move to inbox or Archive, Delete, Mark as unread or read,
  Snooze; Move to…, Label as…, Mute or Unmute; Find emails from the
  sender. The app's own items (Star, Remind me, VIPs, Copy Gmail link)
  come after. Right-clicking one of several ticked conversations acts on
  all of them. Not included: Forward as attachment, Add to Tasks, Open in
  new window. "Find emails from" is not offered when the sender's address
  contains `_`, `%` or `*`.
- **The label colour sheet also shows Gmail's colour preset.** Some labels
  that have a colour in Gmail on the web arrive from Gmail with no colour,
  or with a neutral grey, and were drawn uncoloured. The app now also reads
  the "preset" Gmail may attach to a label, shows it in the "Current:"
  line ("preset DARK_GREEN", "unknown preset", or "no preset (list and
  get)" / "(list only)" when Gmail sent none), and draws the label with
  that preset's colour when Gmail's own colour is missing or the neutral
  grey. Such labels are read one by one, at most every six hours. Whether
  Gmail really sends the preset to this app is not known yet: the missing
  colours are not reported as fixed. Removing a colour that Gmail keeps as
  a preset now says so instead of reporting success.
- **The label colour sheet says what is stored.** "⋮" → Label color →
  Choose color now shows a line "Current: #rrggbb" (with the text colour,
  and "not in this palette" when the colour is not one of the swatches
  offered) or "Current: none", for the colour on Gmail and for the one
  picked only on this Mac. The sheet offers 64 of Gmail's colours, so a
  label can have a Gmail colour with no swatch ticked. In dark appearance a
  very dark label colour (a dark grey, black) is lightened in the sidebar
  just enough to be seen, instead of a nearly invisible fill with an
  outline that looked like "no colour"; light appearance is unchanged.
  Known open point: some labels with a colour on Gmail are still drawn
  without one, and the cause is not known yet.

- **Sidebar and Settings touch-ups.** The Settings window is titled just
  "Settings". The "+" next to Labels has the size of the
  "+" of "Add view"; the label "⋮" is three small dots. In Settings →
  Signatures the "Defaults" menus are left-aligned and equally wide.

- **The Dock badge goes away when you quit.** The unread count stayed on
  the Dock icon after quitting; it is now cleared at quit, and at launch if
  a crash or force quit left one behind.

- **Organize Labels keeps families together.** In Organize Labels the
  sublabels are listed under their label, indented. Dragging a label moves
  it with all its sublabels; a sublabel can be reordered among its siblings
  but cannot be dragged away from its label, and a label cannot be dropped
  inside another family. The label picker and the Labels view list labels
  in the same order.

- **Labels like Gmail: the label menu.** Each label in the sidebar has
  Gmail's menu, on "⋮" (shown on hover and on the open label) and on
  right-click: label colour, show in label list (show, show if unread, hide),
  show in message list (show, hide), edit (rename, nest under another label),
  remove, add sublabel, and Organize Labels. Changing a parent label's colour
  changes its sublabels too, at any depth; the colour picked last is the one
  shown, and a new sublabel takes its parent's colour. Renaming or moving a
  parent takes its sublabels with it; removing a label removes its sublabels
  and the saved views that show it, after a confirmation that names them
  (conversations are kept). A label hidden "in message list" no longer shows
  its chip in the thread list. Label edits need a connection: offline, the
  action says so and does nothing.

- **Signatures follow Gmail by themselves, with their look.** The signature
  set in Gmail for each sending address is copied in automatically (at
  launch, when an account is added, and when a compose window opens, at most
  every five minutes); "Import from Gmail" is gone. A Gmail signature becomes
  the default for new messages only when none is set; the default for
  replies stays yours to choose in Settings → Signatures. A signature you
  wrote here is never overwritten or deleted by Gmail; one removed on Gmail
  stays, marked "No longer on Gmail". The compose window has Gmail's pen menu
  to pick a signature or none. The message is sent with the signature's
  formatting from Gmail (fonts, colours, links, tables; images are dropped)
  as long as you did not edit the signature. In the compose window such a
  signature is shown once, as a read-only block with that look, under the
  text; "Edit signature as text" in the pen menu turns it into plain text
  you can change (it is then sent as typed).

- **Your own messages show the right account's photo.** With two accounts
  that share a sending address (one account's address is a "send as"
  address of the other), a message you sent showed the other account's
  profile photo. It now shows the photo, or the initial, of the account the
  message is in.

- **Pasting a signature copied from Gmail.** In Settings → Signatures, ⌘V
  of a signature copied from Gmail's settings page (into an empty box, or
  over the whole text) keeps its look: fonts, colours, links and tables;
  images are dropped. The sheet shows the look above the text; editing the
  text, or "Remove formatting", makes it a plain signature. For the Gmail
  signatures the API does not hand over (it gives one per address).

- **Signatures per account.** DreaMail → Settings (⌘,) → Signatures: several
  signatures per account, a default for new messages and one for replies per
  sending address, and import of the signatures already set in Gmail. The
  compose window inserts the right one, replaces it when From changes, and
  has a menu to pick another or none. Text typed under the signature is never
  removed.

- **Fixed: messages with slow or missing remote images.** A message whose
  remote images are slow or gone now opens at its full height at once, instead
  of a clipped box for up to 30 seconds. Images still loading are no longer
  shown as failed, and DreaMail's own copy of the images for later opens is
  fetched only after the message view has finished loading.
- **Notification details per account.** "Show sender and subject in
  notifications" is now chosen for each account in Settings → Accounts.
  Existing accounts keep your current choice; new accounts start off. Switching
  it off withdraws that account's notifications from Notification Center. Gmail
  filters show one account at a time, and the Settings sidebar separates
  per-account settings from app settings.
- **Darker date headers in the thread list.** "Today", "Yesterday", "Last 7
  days" and the other section headers use the primary text colour.
- **`make run` starts with the real account.** The fictional demo inbox now
  needs `make run DEMO=1` or `make demo`.
- **Row actions on hover, star on the left.** With the pointer on a
  conversation, archive, trash, mark as unread or read and snooze appear at the
  right end of the row, in this order, as in Gmail. The star now sits to the
  left of the sender.
- **Unread count on each profile photo.** The account rail shows each
  account's unread count as a badge in the top-right corner of its photo ("99+"
  above 99). The badges add up to the Dock badge when that counts all accounts.
- **Google Calendar interface (off).** Behind the `DREAMAIL_CALENDAR` build
  switch (empty by default): connect Calendar per account and choose the
  calendars that count (primary by default) in Settings → Accounts; on an
  invitation, see whether you are free, add it to your calendar, and have your
  answer saved there after the e-mail reply. Nothing changes in the app.
- **Snooze aligned with Gmail.** Conversations snoozed in Gmail on the web or
  the phone now appear under Snoozed (Gmail still wakes them). Removing an
  account first deletes its data, then puts its DreaMail snoozes back in the
  Gmail Inbox within ten seconds; what could not go back is reported. A
  conversation moved back to the Inbox elsewhere reappears at once; a snoozed
  conversation that is trashed or marked spam no longer comes back.
- **Google Calendar groundwork (off).** Behind the `DREAMAIL_CALENDAR` build
  switch (empty by default): a separate consent, availability next to an
  invitation, the answer also written on the calendar (the e-mail reply is
  always sent), add to calendar. Only the Calendar grant and the chosen
  calendars are stored, encrypted and deleted with the account. Nothing changes
  in the app.
- **OpenPGP groundwork (off).** Recognition of OpenPGP/MIME and inline
  messages, exact signed-byte extraction, and the security and rendering rules,
  behind the `DREAMAIL_PGP` build switch (empty by default). No library, no
  interface and no change in behaviour yet.
- **Gmail filters can be edited.** Filters can now be created, edited and
  deleted in Settings → Gmail filters, with an approximate preview of the
  matching mail on this Mac and a confirmation before saving a filter that
  deletes mail or hides it from the Inbox. Gmail has no update call, so an edit
  creates the new filter and then deletes the old one; if the delete fails both
  are listed. Forwarding filters are still edited in Gmail.
- **More Gmail shortcuts.** Mute (`m`), mark as important or not important (`+`
  or `=`, `-`) and move to (`v`, which also leaves the current label or Trash),
  each with undo, also in the Message menu, the command palette and the
  conversation's More menu. Inside a conversation: next and previous message
  (`n`, `p`) and expand or collapse all (`;`, `:`). The `?` help lists the
  compose formatting keys. Mute relies on a Gmail label the API may refuse; if
  it does, the conversation comes back with a message.
- **Label colors on Gmail.** In the label organizer you can change a label's
  color on Gmail (from Gmail's own palette, so the web and the phone show it
  too) or remove it, separately from the Mac-only color, which still wins on
  this Mac.
- **Safer calendar invites.** A hostile or malformed invite can no longer slow
  the app down, and a reply goes only to the single organizer, who is always
  shown together with the identity you answer from. The reply is rebuilt from
  checked fields and never copies lines the sender wrote. Updated invites ask
  again and never show an answer given to another organizer; repeating events
  and received replies are labelled. Answers are stored in the encrypted
  database and deleted with their message; answers given before this change are
  forgotten, so those invites show their buttons unselected again.
- **Fewer duplicate CI runs.** A change that touches only documentation
  (`docs/`, `reviews/`, `.claude/`, `CHANGELOG.md`, `CLAUDE.md`) no longer
  runs the macOS build and tests, on its pull request into `main` or on
  `main`. Only `main` saves the build cache. On `main`, runs for different
  commits no longer cancel each other, so every merged commit is tested.
- **Remote images are kept after the first open.** Remote images of messages
  you open with images allowed are now kept encrypted with the message, so
  later opens (also after a relaunch) usually show them without asking the
  sender. The first time you open such a message, the sender is asked twice for
  each image (once by the message view, once by DreaMail to keep a copy);
  images a sender makes uncacheable still load from the sender every time.
  Nothing is downloaded for mail you have not opened.
- **Accent colour setting.** Settings ▸ Appearance ▸ Accent color picks the
  colour for selected rows (sidebar, Settings, message list; macOS 26 and
  later), buttons, links, badges and highlights, live in every window; Default
  keeps DreaMail's blue and the system selection colour. Text on the accent
  turns white or black to stay readable (4.5:1), and accent text on the app's
  backgrounds is darkened or lightened just enough to stay legible.
- **Dock badge follows your actions and tells you when macOS hides it.**
  Reading, archiving, deleting or snoozing a conversation updates the unread
  count on the Dock icon immediately, also for accounts not shown in the
  sidebar, and it is repainted when you return to the app; above 999 it reads
  "999+". Settings ▸ Dock badge shows whether macOS allows the badge, with a
  button to System Settings ▸ Notifications.
- **Remote images now load by default when you open a message.** Opening
  includes moving to a conversation in the list while the reading pane is
  showing, and landing on one after archive or delete. The sender can then see
  that you opened the message and when, your IP address and your mail client.
  Installs that never chose a setting follow the new default; a stored choice
  is kept. To go back, choose Settings → Appearance → Load remote images → Ask
  each time (or VIP senders). Exceptions: mail in Spam never loads remote
  images without its own click, conversations you have not opened are never
  loaded in advance (the background pre-render stays blocked), and holding an
  arrow key opens only the conversation where you stop. `SECURITY.md` has a new
  "Remote images" note.
- **Inline images survive a relaunch.** Inline images of a conversation you
  opened before now appear without downloading again, even after quitting: they
  are kept in the encrypted local database (up to 200 MiB, least recently used
  out first) and deleted with their mail.
- **Conversations read like Gmail's.** In the reading pane the messages of a
  conversation are flat rows (avatar, bold sender, date, one-line snippet)
  split by a hairline, instead of cards; opening a message keeps its header in
  place.
- **Label chips shaped like Gmail's.** A compact rounded rectangle in the
  label's colour, with no outline (kept only on near-white labels, on the
  selection highlight when a chip would blend into it, and on colour dots).
- **The account's colour is a ring, its label is its title.** The account's
  label colour is now a 3 pt ring around its avatar, and the label (e.g.
  "Work") is the account's title in the switcher and Settings instead of the
  sender name; the colour can be chosen even without a "Send as" name. The
  account pill is gone.
- **Crisper, monochrome sidebar icons.** Sidebar and Settings sidebar icons
  are drawn at the row title's size, in medium weight, so they read less soft
  and large; they follow the "Sidebar icon size" setting in System Settings ▸
  Appearance. The selected row's icon is the filled glyph in the text colour
  (white on the accent selection of a focused sidebar), no longer tinted with
  the accent colour, in active and inactive windows and with any accent
  colour.
- **Account photos.** The account switcher and the Accounts settings show each
  account's own Google profile photo instead of the initial disc. The photo
  URL comes from the profile DreaMail already reads (no new permission, no
  new sign-in); the image is fetched only from Google's photo hosts, without
  the account's token, at sign-in and then at most once a day, and kept
  downscaled in the encrypted database with the account. Removing the account
  deletes it. For an account without a photo Google usually returns a
  generated letter image, and that is what is shown. The initial disc stays
  until a first photo is stored (so also while fetches fail), when Google
  gives no usable photo, and in demo mode.
- **CI fails on compiler warnings and checks the scripts.** A Swift or C/ObjC
  warning in the app, relauncher or unit tests fails the CI build (the UI-test
  target is not gated; local builds are unchanged). Release binaries are
  still built without the flag, but the CI run that `make release` waits for
  fails on warnings, for example a new deprecation after an Xcode update on
  the runner. The Python tests of the helper scripts run on every push, and
  shellcheck covers every shell script. `make checks` runs the Linux checks
  locally.
- **Choose the colour of each account's label.** "Edit Account Labels…" now has
  a colour per account: the system colour picker, the label organizer's
  swatches for one click, and "Default" (the avatar's hue). The colour is drawn
  as a ring around the account's avatar, with a thin outline when it is close
  to the background. The colour stays on this Mac, is never sent to Google, and
  is removed with the account.
- **Faster first open, and inline images are not downloaded twice.** The first
  conversation you open is ready sooner, and re-opening a conversation with
  inline images no longer downloads the images again. Deleted mail leaves the
  in-memory reading cache at once.
- **Spell check in several languages at once.** Settings ▸ Spelling and
  grammar ▸ Check spelling in ▸ Specific languages (for example English and
  Italian). Each paragraph is checked in its own language, and a word spelled
  correctly in any chosen language is not underlined.
- **Compact section breaks in the thread list.** Between "Last 7 days",
  "Last 30 days", "Older" and the other sections there was an empty band about
  two rows tall. The next header now follows the last row after a small gap,
  scaled with the list's font size.
- **Label colours you can read, as in Gmail.** Label pills are drawn in the
  label's Gmail colour as a solid fill, with Gmail's text colour when it is
  readable on it (4.5:1) and black or white otherwise. Only near-white labels
  get a thin grey outline on a light row; on the selection highlight a chip
  that would blend in gets one too. Colours changed in Gmail now show after the
  next sync; a colour picked in the label organizer still wins, and "Gmail
  color" goes back to Gmail's. Labels with no Gmail colour and no colour picked
  here are neutral grey, as in Gmail. Same rule for the reading pane, the
  Labels filter, the label picker and the organizer.
- **A single message opens at its full length.** Selecting a one-message
  conversation no longer shows a reduced card first: the message is open from
  the first frame, fills the reading pane while it loads, and stays open. A
  message seen before, or pre-rendered while browsing, appears at its full
  height without growing.
- **Monochrome sidebar icons, as in Gmail.** Sidebar, Settings-sidebar and
  list-header icons are grey outline glyphs; the selected view gets the filled
  glyph, a darker tint and a semibold title. Colour stays for label colours, the
  starred star, badges and warnings.
- **Deleted mail is gone, not just hidden.** Deleted content is overwritten in
  the mail cache and removed from the search index when it is deleted, and old
  copies are cleared from the cache's write-ahead log within seconds of a
  deletion and at least every five minutes. A deleted message's opened
  attachment copies and its conversation's notification go with it. Gmail
  responses are no longer written to an on-disk HTTP cache, and the old cache
  files are removed. `SECURITY.md` has a new section, "What deleting means",
  with what this does and does not cover (SSD and backup copies, the short
  window before clean-up, files handed to other apps).

- **Default shortcuts and layout follow Gmail on the web.** `u` now goes back
  to the conversation list (it was mark read/unread: use Shift-I / Shift-U,
  which now only mark read / unread, or bind the toggle again in Settings), `o`
  opens, `]` / `[` archive the open conversation and move on, Shift-N
  refreshes, `g b` and `g l` go to Snoozed and Labels, `*` then a / n / r / u /
  s / t selects, and ⌘⇧C / ⌘⇧B / ⌘⇧F / ⌘⇧9 work in compose. The default for
  opening a conversation is now the reading pane beside the list, also on
  installs that never chose a style (a stored choice is kept); browsing with
  j/k therefore opens each conversation, which marks it read sooner and, with
  the default image setting, loads its remote images (see the remote-images
  entry above). Custom keys are kept; a new default that collides with one is
  left unbound.
- **AI features and the local MCP server are off.** A build setting
  (`DREAMAIL_AI_FEATURES`, empty in the tracked configuration) decides it, not
  a preference. Off means no Ask AI, summaries, AI drafting, suggested
  replies or AI sorting, no request to any model provider or to Ollama, no
  stored provider credential read, and no MCP listener even if an earlier
  build had it enabled. Install and release builds take the setting from the
  tracked configuration only and check the built app. The code is kept. For
  when it is turned on again: a saved key or sign-in is only ever sent to the
  origin it was entered for, consent is tied to scheme, host and port,
  cross-origin redirects are refused, and the helper scripts refuse plain HTTP
  to anything but a loopback address.
- **Removing an account now removes everything of it.** Besides cached mail and
  the sign-in: opened attachment copies, saved views for the account, snippets
  available only to it, its sync and filter settings, its notifications, recent
  searches, and Ask AI chats that may contain its mail. The confirmation
  lists all of this. If the removal fails nothing is deleted and you are told;
  a removal interrupted by a quit is finished at the next launch. The advice to
  remove and re-add an account to grant the filters permission is gone: signing
  in again is enough.
- **Notifications are generic by default.** "New mail", "Follow-up reminder" and
  "Scheduled message sent" with no sender or subject. Settings → General →
  Notifications has a switch to show sender and subject; the message preview is
  never shown.
- **Errors in the system log carry no mail data.** Database, sign-in and
  text-layout errors log an error type and code, not SQL text, file paths or
  text from the message being written; a failed launch no longer writes them
  to the crash report. Gmail errors in banners show the status, the reason and
  Google's one-line message (up to 160 characters) instead of the raw response.
- **The database dependency is pinned by commit.** GRDB with SQLCipher is fixed
  to an exact commit instead of a tag, and CI and release builds download it
  afresh so its checksum is verified every time. `docs/DEPENDENCIES.md` records
  where it comes from and how to upgrade it.
- **This fork has its own identity and its updater is off.** Bundle
  identifiers are now `io.github.bateman.*`, so the app keeps its own
  container, settings and Keychain items and starts fresh: nothing is migrated
  from a `dev.ronboger.MishMail` install (the README lists the cleanup steps).
  The in-app updater does nothing unless a release channel is configured at
  build time, and stays off on any copy without a Team ID even then. An update
  must carry the installed app's bundle identifier.
  `scripts/update-dreamail.sh` needs `--repo`, refuses anything not strictly
  newer unless `--allow-downgrade` is passed, checks the signature against the
  installed app's identifier and Team ID, and downloads over HTTPS from that
  repository's releases only.
- **An old unencrypted mail cache is never written to again.** When a legacy
  plaintext cache cannot be encrypted at launch (another copy is running, or
  the file is busy), DreaMail opens it read-only: sync, queued edits,
  scheduled sends and draft saves pause, a strip that cannot be dismissed says
  so, and account or settings changes are refused with a notice. A cache too
  old to read without migrating shows "Finish encrypting your mail" instead of
  an empty mailbox. The next launch retries the encryption.
- **The diagnostic log no longer holds addresses or server replies.** It
  records a per-install account tag, the request path without identifiers, the
  status and Google's reason codes. The file is private to your user, rotates
  at 512 KiB or 7 days, and a log from an earlier version is deleted at
  launch. Entries already in the macOS unified log from earlier versions
  cannot be removed and age out with the system's retention.
- **Sign-in can no longer be stalled by idle local connections.** The
  temporary sign-in listener allows 16 connections, closes each after 10
  seconds, makes room for a new one by closing the oldest that has sent
  nothing, and closes them all when sign-in ends.
- **CI runs with a read-only token and pinned tools.** Actions are pinned to
  commit SHAs (Dependabot keeps them current), XcodeGen is a checksummed
  2.46.0 release, a skipped test that is not on the allowlist fails the job,
  and a check fails the build if a workflow loses its pins or its
  `permissions` block.
- **The compose caret-scroll tests no longer fail on a slow runner.** They
  waited a fixed 150 ms for a scroll the editor defers by 50 ms; they now wait
  for the deferred scroll itself.
- **Notion Mail is gone from the app.** The "Moving from Notion Mail" pane,
  its Cmd-K entry and the onboarding callout are removed. Snippet import reads
  only DreaMail's own format: a JSON array of objects (or one object) with
  `name` and `body`, or CSV with `name` and `body` columns. It no longer
  unwraps `{"snippets": […]}` files, guesses other key or column names, or
  rewrites `{{First Name}}`-style variables. A newly imported `{{First Name}}`
  (or `{firstname}`, `{today}`, `{sender}`…) is sent as literal text, with no
  warning; snippets imported earlier are unaffected. Compose still expands
  `{first_name}` and `{{first_name}}`.

- **A draft no longer disappears from Drafts while you write it.** Each
  autosave removed the old draft from the local mailbox and wrote nothing new
  until compose closed. A new-message draft vanished from the Drafts list, and
  a reply draft's conversation dropped out of Drafts on the next list refresh.
  Autosave now stores the saved draft from Gmail and drops the old one in one
  step, so the row and the open conversation stay in place.
- **A conversation shows that it has deleted messages, as Gmail does.**
  When some messages of a conversation are in the Trash and others are
  not, the reading pane shows the line "N deleted messages in this
  conversation" with "View". "View" shows them in place, dimmed and marked
  "In Trash"; "Hide" puts them away again. Each has "Restore", and the line
  has "Restore all": they take the messages out of the Trash on Gmail and
  back into the conversation. A deleted message shown this way loads no
  remote images until you ask, and is not checked for OpenPGP. Deleted
  messages stay out of the list row, search, counts, quoted replies and
  the assistant.

## [0.7.0] - 2026-11-13

- **Compose links now read naturally** — links with display text render as the
  blue underlined label in the editor; MishMail no longer exposes the backing
  `[label](URL)` syntax while drafting. Draft storage, ⌘K editing, and sent HTML
  remain unchanged.
- **Spell check no longer rewrites words.** Compose marks a wrong word with
  the red underline and offers corrections on right-click, but it never
  changes text by itself.
- **Return in compose no longer flickers.** The body scrolled down one line
  and snapped back each time a new line made the editor grow.
- **Fixed a crash after typing in compose.** A text layout error during a
  system correction popup could crash the app on the next key press.
- **The thread view no longer shakes after a message opens.** Mail sized in
  viewport units (`vh`, `vmin`) made each message card resize itself several
  times. The reading pane now pins those units once, so a card settles at one
  height.
- **Bcc'd mail now shows which of your addresses it reached.** When To and Cc
  name none of your addresses (Bcc, a mailing list, a forward), the message
  header adds a "VIA" row with the address from the `Delivered-To` chain.
  Reply and the unsubscribe email now send from that address when it is one
  of your send-as aliases.

## [0.6.1] - 2026-11-07

- The reading pane tracks message height and scroll position for inline reply pinning only while that feature needs them.
- Inbox date grouping reuses calendar boundaries across rows. Typo-tolerant search compares fewer characters, and plain-text messages with many links take less work to prepare.

## [0.6.0] - 2026-11-07

### Added
- Ask Mish supports GPT-6 tool conversations, with model, thinking, speed, and new-chat defaults in the model picker.
- **AI draft in compose.** Give a short instruction ("ask for two more
  days"); the draft streams into a separate preview. **Use draft** applies
  it and **Undo** restores your text. Rewrite, shorten and tone changes work
  on a selection or the whole draft.
- **How I write** (Settings → AI): set tone, sign-off or a booking link once.
  Drafts, suggested replies and Ask Mish use it.
- **Summaries know when they are stale.** A saved thread summary is flagged
  for Refresh when a new reply arrives.
- **Paste a recipient list.** A pasted list (commas, semicolons, new lines,
  or a column of addresses) becomes one chip per mailbox, without
  duplicates. A comma inside a quoted name no longer erases what you typed.
- **Clickable links in plain-text mail.** Web links and addresses in a
  plain-text body open in the browser or a new message.
- **Cmd-K acts on checked conversations.** Archive, Trash, Star, Mark Read,
  Snooze and Label in the palette apply to the whole selection.

### Fixed
- Failed draft saves keep the editor open. Scheduled sends take ownership of offline drafts when the queue write succeeds.
- Undo Send and Ask Mish confirmations act on the specific message or action shown.
- Saved views resolve conflicting filters, and overlapping searches and syncs keep their own progress.
- Gmail sync now paces each account for the 6,000-unit minute limit on new
  Google Cloud projects and counts each message in a batch at its format-specific cost.
- **Compose no longer hides the last lines of a reply** at a larger text
  size. The body is sized from the real text layout.

### Changed
- The inbox, composer, and message reader have more space. Selectable plain-text links use the app accent, and mail from your own address can show its configured sender name.
- **Faster everywhere.** A performance pass across launch, the thread list,
  the reading pane and sync:
  - The mail cache now uses its encryption key directly instead of running
    a 256,000-round key derivation on every database connection (about
    75 ms each). The first launch after updating converts the file once,
    which takes a few seconds on a large mailbox.
  - Inbox, Promotions, Social and per-account lists sort from an index
    instead of sorting every row on each reload. Search no longer fails
    silently on very broad queries.
  - Arrow and j/k browsing no longer re-renders the whole list and window
    on each key press.
  - Inline-image mail, remote-image mail and height measurement no longer
    do heavy HTML work on the main thread.
  - Contact mining runs off the main thread. Background polling no longer
    re-fetches send-as identities or rewrites every label each minute, and
    unchanged messages and threads are no longer rewritten during sync.
  - Arrow and j/k browsing re-renders only the selection, not the list.
  - Bulk archive/trash/star/read on a multi-selection writes all rows in
    one transaction and sends at most four Gmail requests at a time per
    account.
  - Sync decodes and parses messages in parallel off the sync actors, and
    HTML stripping no longer recompiles its regexes per message.
  - The settings badge refresh, split-compose thread lookup and deep links
    no longer read the encrypted database on the main thread.
  - Opening a conversation no longer rebuilds the window toolbar. The
    rebuild was more than half of the main-thread work of each open.

## [0.5.0] - 2026-09-29

### Added
- **Message and Go menus.** Reply, Reply All, Forward, Archive, Trash,
  Star, Read/Unread, Snooze and Label are in the menu bar, and Go jumps to
  any mailbox or saved view. Help → Keyboard Shortcuts opens the list.
- **VoiceOver reads a thread row as one item** ("Unread. Alice. Subject.
  3 messages. Starred…") with Archive, Trash, Star and Snooze actions.
  Toasts and errors are announced; icon-only buttons have labels.
- **Empty lists say why.** First sync shows progress; Trash, Sent, Drafts,
  Starred and Snoozed have their own text; a filter that hides everything
  offers **Clear filters**.
- **Handle with Mish** — a wand button in the conversation toolbar opens
  Ask Mish, starts a fresh chat on the "Handle with Mish" model (Settings →
  AI; it follows the Ask Mish model until set), and asks the agent to work the
  open thread: look up related mail, draft the reply, or report that nothing is
  due. Sends still stop at the confirm card.
- **Model errors show the provider's message** — an HTTP 400/4xx from Claude,
  OpenAI-style, or Ollama endpoints now surfaces the server's own error text
  ("thinking.type: …", "messages.3.content: …") instead of the bare status.
- **Works on a plane.** Drafts saved without a network go to a local
  **Outbox** (sidebar) instead of failing, and upload to Gmail Drafts on
  reconnect; the compose footer reads "Saved offline". Archive, star,
  read/unread, snooze, labels, spam and trash made offline are queued and
  replayed before the next sync, so Gmail no longer reverts them. A Send
  that finds no network waits in **Scheduled** as "Waiting for connection"
  and goes out on reconnect instead of bouncing back into compose.

### Fixed
- **Sync no longer stalls on Gmail rate limits.** Requests are paced per
  account below Gmail's quota, a limited batch waits instead of exploding
  into single fetches, and history is committed in slices so one failure
  costs a slice, not the pass. A large delete in Gmail no longer blocks
  sync, and history that expired while offline reconciles cached labels
  and removes mail deleted meanwhile (Trash and Spam included).
- **Legacy mail bodies decode.** ISO-8859-1, Windows-1252, Shift_JIS and
  ISO-2022-JP messages no longer show as blank.
- **A send that timed out is not sent twice.** Each message carries a
  stable Message-ID, and a queued resend first checks Sent.
- **A rejected archive, trash or label edit reverts** instead of staying
  wrong locally.
- **Ask Mish errors are honest.** A provider error mid-stream or a stream
  that ends early shows an error, not a finished-looking answer; hitting
  the length limit or a refusal says so. Busy (429/529) and transient
  failures retry with backoff. Retry no longer duplicates your message.
- **Long threads keep their newest messages** in summaries and Ask Mish
  context; quoted trails are dropped and each message is labelled.
- **The Sync button appears only for sync errors.**
- **The pointing-hand cursor no longer sticks** after hover-archive.

### Security
- The Ask Mish confirm card shows the whole draft and makes hidden text
  visible (blank-line and space runs, zero-width, bidi, tag characters,
  combining floods). Every Ask Mish write needs a click, and create_draft
  warns about off-thread and Bcc recipients like send_draft.
- The update relauncher accepts only a UUID plan for the enclosing
  MishMail.app, and strips quarantine only from a bundle signed by its own
  Apple-anchored team. The updater checks the same Apple anchor.
- The MCP server has a read deadline, a connection cap and a constant-time
  token check; a huge number in a tool argument no longer crashes the app.
- One-click unsubscribe blocks numeric and IPv6 forms of private hosts.
- More risky attachment types (.terminal, .fileloc, .mobileconfig, .html,
  macro documents, …) ask before opening.
- Sender icons are drawn locally; sender domains no longer go to Google.
- Discarding a draft, removing an account or AI provider, blocking a
  sender, and deleting a view now ask first.
- **No more sticky "won't sync" banner offline.** Connectivity failures on
  any sync (background, manual, or the follow-up after a save or edit) now
  flip the sync control to "Offline · N to sync" with a passing notice on
  manual sync; the orange banner is reserved for errors that need you.
  Reachability is watched so queued work replays as soon as the network
  is back, not at the next poll.
- **A mailto: link no longer opens a second MishMail window.** Email links
  from other apps (browsers, Notion Calendar) now land in the window that is
  already open. A duplicate delivery of the same link within two seconds is
  ignored while its card is still up, so no second compose card is queued;
  re-clicking a link after dismissing the card still composes.

### Changed
- **Ask Mish costs less and reports cost fully.** Claude requests use
  prompt caching; Ask Mish turns now count toward Settings → AI spend,
  priced by the model actually used, including cache tokens. Opus 4/4.1
  prices are corrected. Thinking effort raises the output limit.
- **Text size** steps match the Settings picker and now apply to the
  compose body.
- **Ask Mish thinking works on hosted models.** The Think control is no
  longer local-only. Claude, GPT-5, Grok, Gemini, and OpenRouter models that
  can think send that effort on the wire (off / low / medium / high / extra
  high). Models that cannot think ignore it.
- **The model picker leads with models worth using.** Browse groups Frontier,
  Strong, and Current, and hides older ids such as Claude 3.5 Haiku and GPT-4o.
  A Show menu sets the floor (Frontier / Strong / Current / All). Search still
  finds the full list. Right-click a thinking model to set Ask Mish thinking.
- **MailStore command work is split out of the observable hub.** Sync,
  mutations, compose/drafts, reminders, AI triage, and account lifecycle live
  in `MailStore+…` files and Support policy types. The main class keeps UI
  state.
- **CI runs on every pull request and every push to main.** Unit tests and
  the app build are one job; the UI smoke suite is a separate job so a UI
  hang cannot hide unit-test results.
- **README privacy copy matches hosted AI.** Mail stays on this Mac except
  Gmail API traffic; a hosted model you assign can receive that task's mail
  text after host consent. Silent auto-sort still refuses cloud providers.
- **The unit-test target includes domain sources by directory.** New
  Gmail/Store/Auth/Support files no longer need a `project.yml` line. App-only
  files stay on an exclude list.
- **Ask Mish hides stale models in the picker.** Grok 4.2, Grok 2/3, image
  and non-reasoning ids, and Gemini 1.x/2.x no longer fill the browse list.
  Grok defaults to Grok 4.6. Gemini defaults to 3.7 Flash. A stored stale
  assignment (drafts, summaries, triage, Ask Mish) moves to that default.
  Search still finds the full list.
- **Compose From is a keyboard control.** ⇧Tab from To lands on the sending
  address. ↑↓ change it in place, Space or ↩ open the list, type a letter to
  jump, Esc closes the list without closing the draft. Rows show the display
  name, the mailbox it sends through, and a Default badge.
- **Ask Mish confirms show the draft body.** Create-draft and send-draft cards
  include a body preview. Return no longer confirms those actions. Send aborts
  if the draft changed after you confirmed.
- **Auto-sort stays on this Mac or the LAN.** If Triage is a cloud model,
  auto-sort skips so new-mail snippets are not uploaded. Ollama on a private
  LAN still runs. Settings says so.
- **Custom model hosts need a confirm.** A base URL that is not a shipped
  preset must be acknowledged in Settings before mail is sent there. Consent
  matches scheme, host, and port.
- **Long Ask Mish chats compact old tool results.** Later turns no longer
  resend every search and list payload. List tools keep a leading page.
- **mcp.json no longer stores the MCP bearer token.** The token stays in the
  Keychain. Helper scripts read it from `MISHMAIL_MCP_TOKEN` or
  `~/.config/mishmail/mcp-token`.

### Added
- **Moving from Notion Mail.** Settings lists a migration pane first: what
  to save before 22 Sep 2026, how drafts/scheduled mail stay in Gmail, and
  a JSON/CSV snippet importer that reads Notion exports (`shortcut`/`content`,
  `{ "snippets": […] }`, `{{First Name}}`). Cmd-K has “Moving from Notion
  Mail…”. README has the same steps.
- **Sign in with OpenRouter.** Settings → AI → Subscriptions can open a
  browser login and mint an API key for this app, the same PKCE flow Pi
  uses. You can still paste a key. The minted key stays in the Keychain.
- **Ask Mish shows its work.** Tool calls stream as live status rows you can
  expand (query, result, and clickable threads). Empty chats offer three
  starting prompts. After an answer, follow-up chips continue the turn. The
  open-thread chip names the subject. Local models get a Think control on the
  panel. Hosted chats get Fast vs Default. Confirm cards can open the draft
  in compose. Compose AI edits show a before/after strip with Keep and Undo.
- **⌘L copies a Gmail web link to the focused conversation**, Notion-style.
  The clipboard gets a `mail.google.com` URL that opens the conversation
  in the browser (with `authuser` so the right mailbox is selected). Also
  on the conversation ⋯ menu, the thread-list context menu, and in the
  command palette. Yields to typing in search, compose, and Settings;
  works while reading the conversation.
- **Unsubscribe from mailing lists, Gmail-style.** Messages that advertise
  RFC 2369 `List-Unsubscribe` show an Unsubscribe control next to From and in
  the ⋯ menu. After confirm, MishMail prefers RFC 8058 one-click HTTPS POST,
  then a mailto: send through Gmail, then the sender's unsubscribe page in
  the browser. Existing mail without stored headers is filled on open via a
  metadata fetch. Demo newsletters include sample headers.
- **⌘A selects every thread currently loaded in the list** — Gmail-style
  select-all for the existing checkbox multi-select, so the bulk-action bar
  (archive/trash/star/etc.) can act on the whole list at once instead of
  clicking or shift-clicking every row by hand. Only checks what's already
  loaded (the list is infinite-scroll); scrolling in more rows afterward
  doesn't retroactively check them. Never intercepts ⌘A where it already
  means "select all text" — search, compose, Settings, the selectable
  conversation text, and the message body itself all keep native
  select-all, so reading an email and hitting ⌘A still selects the email.

### Changed
- **From picker leads with the email.** Every linked identity used the same
  display name, so the menu was a wall of "Ron Boger — …" and hid the
  domain. Rows now start with the address, drop the name when it does not
  distinguish anyone, and only add "(via mailbox)" when the same address
  exists on another account. Duplicate addresses sort primary first. The
  open menu shows a checkmark on the current identity.

### Fixed
- **Google Gemini shows its mark in the model picker.** Matching uses the
  API host and OAuth vendor, not only the provider label.
- **Attachment chips open from a click anywhere on the chip, not only the
  filename.** Padding and the gray fill sat outside the Quick Look button,
  so clicks on the icon, size, or empty chrome did nothing. The whole chip
  is now the hit target. Eye and Save keep their own buttons.
- **↓ in Ask Mish no longer opens the next email.** Arrow keys first scroll
  the chat (or the conversation beside it). If there is nothing to scroll,
  they only move the list highlight. Enter still opens the thread.
- **Opening a thread from search could show the same image twice and hide
  the PDF.** A full re-fetch (CID inline / attachment recovery) fed the
  chip list parsed rows whose SQLite `id` was still nil. SwiftUI ForEach
  then treated every chip as one view. Chips now key off a stable part
  identity, and the re-fetch returns the inserted rows. Clicking a file
  chip Quick Looks it; Esc closes that preview instead of the thread.
- **Changing From after the first autosave still sent through the original
  mailbox.** New compose pins the Gmail API to the selected identity, not
  the autosave draft's account. The old pin made a From change (e.g. to
  berkeley after inserting `/bball`) send via the default mailbox, and
  Gmail rewrote From to that mailbox's default send-as address.
  Replies still stay on the thread's mailbox. Changing From also dirties
  the draft so the next save migrates it.
- **Multi-select `h`/`b` snooze only snoozed the last-focused thread, not
  the whole selection.** Every other bulk action (archive, trash, star,
  read/unread, spam) already checked the multi-select before falling back
  to the single focused thread; snooze never got that treatment. Picking a
  date now applies to every checked thread at once, with one combined
  undo toast.
- **Side-by-side compose opens every message in the conversation.** The
  reading pane still keeps one live body renderer (WebKit cost), but ⇧⌘↩
  expands all sent cards so you can read the full thread while drafting.
  Quoted trails stay behind each card's "…" pill. The conversation column
  is also hosted in a `NavigationStack` so the detail toolbar (exit split,
  archive/star, reply, ⋯ More) mounts again.
- **Switching mailboxes on a narrow window no longer dumps you into a
  conversation.** On windows below the three-pane width (~1080pt), clicking a
  sidebar mailbox could land with the top conversation auto-opened, replacing
  the list you asked for. Cause: a consumed-twice selection intent — when a
  SwiftUI selection-change fire found no pending intent it was treated as a
  click, and the "click" opened the quietly pre-highlighted top row. Unmatched
  fires are now treated as quiet (select only, never open). This is also what
  made the SidebarNav UI test fail on every CI run since it was added
  (issue #3) — the runner's window is 1000pt wide.
- **Thread list repaints no longer query the database per row** — building
  each row's right-click menu looked up the newest sender with a synchronous
  encrypted-SQLite query, and SwiftUI evaluates that menu for every visible
  row on every list update, so each repaint paid N queries on the main
  thread. The menu now reads the sender address already denormalized on the
  thread row. Label chips are also computed once per layout rebuild instead
  of re-allocated and re-sorted per row on every pass.
- **"Today" and "Yesterday" sections roll over at midnight** — date buckets
  and the Priority recency window captured "now" only when the list layout
  was rebuilt, so a list left open overnight kept yesterday's mail under
  "Today". The list now recomputes on day change (and time-zone changes),
  and the Labels view refreshes its section order when accounts are added
  or removed.

## [0.4.14] - 2026-08-02

### Added
- **MCP server** — an opt-in, in-process MCP endpoint (Streamable HTTP on
  127.0.0.1) so external AI agents can read and search threads, list and
  create drafts, write persisted per-thread AI summaries (shown in the
  reading pane with model attribution), and manage VIP senders (suggestions
  land in a "Suggested" group). Off by default; Settings → AI → MCP has the
  toggle, a fixed port (default 41888, 0 = random per launch), and copyable
  connect commands for Claude Code, Codex CLI, Gemini CLI, and any
  mcp-remote-capable client. Auth is a Keychain-held bearer token; a
  discovery file (mcp.json) is written next to the database while running.
  No send/archive/trash tools in this first version — drafts stay reviewable.

### Changed
- **Shift+I on an already-read conversation marks it unread** — Gmail's chord
  still marks unread threads read; when every focused or multi-selected
  conversation is already read, Shift+I flips them to unread instead of a
  no-op. Shift+U still always marks unread.

## [0.4.6] - 2026-07-27

### Fixed
- **The update restarts the app. The cause was never the sandbox.** Three
  releases shipped three different relaunch mechanisms, all failing with the
  same LaunchServices -10810, and the real reason was one the earlier fixes
  couldn't have addressed: **every file a sandboxed process writes is
  force-quarantined by the kernel, and the sandbox denies `removexattr` on
  `com.apple.quarantine`** — silently, since the call compiles and just
  returns -1. So the "clear quarantine" step added in 0.4.5 never cleared
  anything, the freshly installed update stayed quarantined, and macOS
  refuses to launch a quarantined bundle that isn't notarized. That includes
  the embedded relauncher, which is why it couldn't start.

  Two changes make it work. The relauncher is now signed **without** the
  sandbox entitlement, so it can actually strip the attribute; the app's
  entitlements are selected through a build variable rather than an
  xcodebuild command-line setting, which applied to every target and was how
  the helper silently inherited the sandbox. And MishMail starts the helper
  **before** the swap, from its own registered, unquarantined bundle — after
  the swap the only copy on disk is the update's, which cannot be launched
  until something unquarantines it.

  `make install` and `make release` now refuse to ship a sandboxed
  relauncher, since the failure is otherwise invisible until an update is
  attempted.

## [0.4.5] - 2026-07-27

### Fixed
- **The restart works — the real cause was quarantine, not the sandbox.**
  0.4.4's embedded relauncher failed to launch with LaunchServices -10810, the
  same error the two earlier attempts hit. It was never a sandbox restriction:
  `ditto` stamps `com.apple.quarantine` onto *every* file it extracts from the
  downloaded zip, and the update only cleared it from the bundle root. The
  embedded relauncher is an app bundle in its own right, so it stayed
  quarantined — and macOS refuses to launch a quarantined bundle that isn't
  notarized, which these builds never are. 33 items in a freshly updated
  0.4.4 were still tagged. Quarantine is now cleared across the whole bundle,
  which is what the earlier root-only version should always have done.

## [0.4.4] - 2026-07-27

### Fixed
- **The update restarts the app, verified end to end.** Two previous attempts
  failed on real hardware: asking LaunchServices for a second instance of the
  bundle we're running from returns -10810, and the sandbox blocks spawning a
  shell to do it instead. MishMail now embeds a tiny second app,
  `MishMailRelauncher`, at `Contents/Library/`. A separate bundle id makes it
  an ordinary "open another app", which the sandbox allows, and it waits for
  MishMail to disappear before reopening it — so nothing conflicts and nothing
  stale is resolved. It has no Dock icon and no UI.

  The helper is built with the app's entitlements and is therefore sandboxed,
  which mattered: a sandboxed process can't `kill(pid, 0)` another one, so the
  first version read "already gone" immediately, reopened MishMail while it
  was still running, and exited before the quit it was waiting for. Liveness
  is asked through `NSRunningApplication` instead.
- **The failure dialog can no longer strand the app.** If the restart does
  fail, MishMail comes to the front before showing the alert — it once sat
  unseen on another Space while the app hung behind it on a closed database —
  and a backstop exits the process if termination is blocked past five
  seconds. Everything is already flushed by then; staying on screen only
  misleads.

## [0.4.3] - 2026-07-27

### Fixed
- **The update actually restarts the app now.** Updating 0.4.1 → 0.4.2 through
  the app worked right up to the restart: the permission panel appeared, the
  grant stuck, and the swap landed — but LaunchServices refused the relaunch
  with "a miscellaneous error occurred" (-10810). Asking it for a second
  instance of our own bundle from inside that bundle doesn't work, and
  replacing the bundle first makes it worse, because the registration it has
  cached points at the copy that was just deleted. The relaunch is now handed
  to a detached shell that waits for the app to exit before opening it: by
  then nothing is running to conflict with, and opening by path re-reads the
  bundle that's actually there.
- **Updates are checked on every launch.** The launch check went through the
  same once-a-day gate as the background tick, and that timestamp lives in
  preferences which survive an update — so relaunching straight into a
  brand-new release surfaced nothing until you pressed Check for Updates by
  hand. A launch is rare and one request is cheap; the hourly tick still
  covers a window left open for days.

## [0.4.2] - 2026-07-27

The first release that existing installs can take through the new in-place
updater, and cut partly to exercise it end to end.

### Fixed
- **`scripts/update-mishmail.sh` no longer prints an `xattr` usage dump**
  mid-install. The recursive form it used doesn't exist on this macOS; the
  quarantine attribute Gatekeeper reads lives on the bundle root anyway, which
  is what the app's own `clearQuarantine` clears.

### Changed
- **`make release` refuses to run unless `HEAD` is exactly `origin/main` and
  the tree is clean.** `gh release create` tags the *remote's* main, not local
  HEAD, so cutting a release with the version bump unpushed publishes a
  correct zip under a tag whose source still carries the old version — which
  is what happened to v0.4.1 and cost a `--cleanup-tag` redo. One comparison
  catches unpushed, behind, diverged, and released-off-a-side-branch alike;
  the clean-tree half covers changes that would land in the zip but not the
  tag.

## [0.4.1] - 2026-07-27

### Changed
- **Updates install themselves** — "Update App" used to download the release
  zip, extract it into a temp folder, and open Finder on it so you could drag
  the app into Applications yourself, with a Gatekeeper warning waiting at the
  end because the verified bundle was still tagged as quarantined. It is now
  one button, **Install and Relaunch**: the same download and verification
  (SHA-256, nested code signature, Team ID continuity, notarization for
  Developer ID builds), then an atomic swap over the installed app and a
  restart. Because MishMail is sandboxed it cannot write its own install
  folder unaided, so the first update asks once for permission to that folder
  and remembers it as a security-scoped bookmark; every later update is a
  single click. The quarantine tag is gone from this path — the update has
  already cleared stronger checks than Gatekeeper applies to an Apple
  Development build, and keeping it would make macOS refuse to launch the
  update at all. A declined grant, a failed swap, or an app running from a
  temporary location still reveals the verified app in Finder, quarantined,
  exactly as before. If a draft is open, the restart asks first.
- **Updates are pinned to the version they claim to be** — signatures prove
  identity, not freshness, so anyone who took over the GitHub account could
  have republished an old, validly signed, vulnerable build under a higher tag
  and rolled the app backwards past every other check. The extracted bundle's
  `CFBundleShortVersionString` now has to match the release it was offered as.

### Added
- **`scripts/update-mishmail.sh`** — updates an existing install from the
  terminal, running the same checks the app does. Mainly for crossing *to*
  0.4.1: builds older than this tag every download as quarantined, and macOS
  refuses to launch a quarantined build that isn't notarized, so updating
  through the old in-app flow ends in a Finder drag and a trip through System
  Settings. Also a recovery path if an in-place update ever fails.

## [0.4.0] - 2026-07-27

### Fixed
- **Instant reading pane on delete-advance** — trashing a conversation took
  ~180 ms to show the next one. The payload was already cached; the cost was
  the `await` reaching it. `ThreadDetailRepository` is an actor, so every read
  costs a MainActor → actor → MainActor round-trip, and the return hop waits on
  the very SwiftUI work the delete just queued (measured: cache *hits* cost the
  same as misses, which ruled out the lookup). Payloads the prefetch already
  produced are now mirrored on the main actor, so the pane paints with no hop
  at all — `open.ready` went from 176–209 ms to 0.0–0.1 ms. `ThreadDetailView`
  also seeds its state at `init`: `.id(thread.id)` remounts it per
  conversation, so `@State` started empty and the pane painted blank for a
  frame before `.task` could run, however fast the data arrived.
- **Single-key shortcuts work while reading a conversation** — `g i`, `j`/`k`,
  `e`, and every other Gmail-style key went dead once focus landed on the
  message text, so a full-window conversation had no keyboard way back to the
  inbox. The key monitor stood down whenever the first responder was an
  `NSTextField`/`NSTextView` — but SwiftUI renders selectable `Text` as a
  *read-only* `NSTextField`, and a conversation is built out of them, so simply
  reading an email disarmed the shortcuts. It now stands down only for
  **editable** text (search, compose, the label-picker query), which is the
  case the check was actually for. Esc no longer wastes its first press
  blurring selectable text either.
- **`g i` (and other go-to shortcuts) leave full-window conversations** — in
  Superhuman-style open, same-mailbox go-to used to no-op and leave you stuck
  inside the thread; it now returns to the list like Esc / the back button
  (cross-mailbox go-to already did via the view switch).
- **Reading-pane cache survives triage** — the payload cache and neighbor
  prefetch were keyed on a global content version that `reloadThreads()` bumped
  on every call. Since trash/archive/star/mark-read each schedule a reload, one
  keystroke evicted all ten cached conversations — including the prev/next
  neighbors the prefetch had warmed 50 ms earlier — so rapid triage always
  landed on a cold payload and the prefetch's work was always discarded.
  Cache validity is now a per-thread `ThreadContentRevision` that only moves
  when a sync actually rewrites that thread's message rows; label-only
  mutations leave every cached body valid. The open pane likewise refreshes
  in place only when its *own* conversation changed, instead of on any DB
  activity anywhere.
- **Gmail Shift+I / Shift+U mark read/unread** — those chords were swallowed
  without effect (`charactersIgnoringModifiers` keeps Shift on letters). They
  now mark the focused (or multi-selected) conversation read / unread. Letter
  single-key shortcuts are also case-insensitive so Caps Lock no longer breaks
  them.

### Added
- **Full-window conversations (Superhuman-style, now the default)** — clicking
  a conversation (or pressing ↩) opens it across the whole window instead of a
  reading pane beside the list; Esc, `g i` (or any go-to), or the back button
  returns to the list. Settings → Appearance → "Opening a conversation"
  switches back to the reading-pane layout.
- **Sidebar on arrow keys** — ← hides the sidebar, → shows it (persisted, and
  now hidden by default). `/` still works with a hidden sidebar: it reveals
  the sidebar and focuses search.
- **Top row pre-selected** — on launch, when switching mailboxes, and when
  refocusing the app, the top conversation is highlighted automatically
  (without opening or marking it read), so ↩ opens it immediately — no
  priming ↑/↓ or click needed.
- **Side-by-side compose (⇧⌘↩)** — view a draft next to the conversation it
  answers. Any thread-bound compose (reply, forward, or a reopened reply
  draft) can expand to a full-window split: the source conversation fills the
  left column, the draft the right. Toggle with ⇧⌘↩, the split button in the
  compose header, or the toolbar exit control; Esc steps back to the previous
  inline/floating placement first, then closes the draft. The same composer
  instance moves between placements, so typed text is never lost.

### Changed
- **Instant triage handoff** — archive, trash, spam, and snooze now publish
  their row/count changes before encrypted-database and Gmail work, and replace
  the reading pane with the next conversation in the same update. Repeated
  actions share a serial persistence tail and one coalesced reconciliation
  instead of blocking the UI and fully reloading after every key press.
- **Faster conversation opening** — reading-pane headers, initial bodies, and
  attachments load off the main actor in one database snapshot. A bounded LRU
  retains actual neighbor payloads, so prefetch work is reused instead of
  discarded and message cards no longer query attachments while rendering.
- **Finder-speed keyboard browsing** — list focus lives on a dedicated
  `ListFocusState` (not a MailStore `@Published`), so holding ↓ / j no longer
  re-renders the reading pane, sidebar, or every thread row. The expensive
  `openedThreadId` still follows after a 150 ms settle (longer under load so
  key-repeat does not hydrate intermediate conversations). Neighbor header/body
  prefetch arms only when a conversation actually opens. Display-order moves
  use an O(1) id→index map. `ThreadRow` takes an equatable model (no
  `EnvironmentObject`) so unfocused rows skip body work on each repeat. The
  first keyboard selection still opens correctly in compact and three-pane
  layouts instead of requiring a priming click or Enter.
- **Lower HTML-mail idle memory** — MishMail retains one warm WebView instead
  of three, keeps only one sent message body expanded at a time, uses a smaller
  quote-analysis cache, builds the CSP fallback only when needed, and releases
  idle WebViews under macOS memory pressure.
- **Aligned participant headers** — compact and expanded message details use
  the same FROM/TO grid; bare addresses truncate in the middle and the
  disclosure chevron has a fixed optical frame.

### Fixed
- **Signing / demo hardening follow-ups** — the signing check only accepts
  certificates backing a currently valid identity (expired/revoked certs no
  longer count); `make release` notarizes and staples before publishing;
  `make run DEMO=0` refuses ad-hoc signing before building instead of after;
  UI-test fixture processes can no longer connect real accounts (same guard
  as the demo); the Settings Google API pane explains instead of silently
  dropping credentials in demo/UI-test processes; and "make default mail app"
  waits out the user-paced system confirmation before reporting failure.
- **Thread list clicks work again after the pre-select open fix** — the
  already-selected-row open affordance no longer mounts a permanent
  `contentShape` + gesture on every row (that hijacked `List` selection on
  macOS). Unselected rows select/open normally; the pre-highlighted top row
  still opens on click via a selected-only overlay.
- **Esc exits side-by-side compose while drafting** — ContentView owns an
  explicit Esc priority ladder (slash picker → command palette → search focus →
  exit split → save & close draft) that runs before the compose-typing
  passthrough, so Esc works with the body editor focused and never relies on
  local-monitor install order. Search focus blurs the sidebar field without
  closing a floating/inline draft; second Esc still saves & closes after
  leaving split.
- **Inline reply scroll no longer fights the thread** — opening Reply keeps a
  stable top `scrollPosition` and one-shot bottom-scrolls the reply target
  above the reserved compose card (re-sticks on late WKWebView growth, disarms
  if you scroll away via content-offset / trackpad). Dismiss restores the
  pre-compose position, including single-message threads via the subject
  scroll id. Pathologically short panes float compose instead of a zero-height
  dock.
- **Personal replies re-surface archived promo threads in Primary** — tab
  placement (`inPromotions` / `inSocial`) now follows the newest *INBOX-bearing*
  message instead of the union of every historical label. A human reply on an
  archived no-reply invite (which still carries `CATEGORY_PROMOTIONS`) returns
  the conversation to Primary instead of staying hidden under Promotions.
  Existing caches recompute on migration v27; optimistic label mutations no
  longer clobber tab flags from the labelIds union.
- **Clicking the pre-highlighted top row now opens it** — the auto-selected
  row produced no selection change, so the very first click in a mailbox did
  nothing. Rows now request an explicit open when the click lands on the
  already-selected thread. The quiet highlight also no longer counts as "a
  conversation is open" for narrow windows, which used to boot the
  reading-pane layout into the wrong column.
- **Inline reply no longer livelocks the app** — the reading pane's measured
  frame fed the inline composer's reserved bottom inset while being measured
  *inside* that inset, so at window heights under ~1050 pt the two values had
  no fixed point: layout oscillated ~50×/s, pegging the main thread and
  growing memory without bound the moment a reply opened. The pane is now
  measured outside the inset, and a UI regression test drives
  reply → side-by-side → back and fails on any recurrence.
- **Source rebuilds no longer trigger recurring Keychain prompts by default** —
  the fictional developer demo uses an isolated, non-secret database key and
  never touches Keychain. Real-inbox launch/install commands now refuse an
  unstable ad-hoc signature and point to Apple's free Personal Team signing
  path; no paid Developer Program membership is required for personal use.
- **Inline reply no longer springs the thread viewport upward** — composer
  motion is scoped to the card, the reading-pane inset changes without
  animation, and short panes continuously resize the card or fall back to a
  floating composer. Growing the pane restores inline presentation rather
  than leaving a sticky one-way demotion.
- **Draft cards disappear during Undo Send** — the Gmail draft remains safely
  available for Undo, but its thread card, banner, and Drafts-list row are
  suppressed until Undo, failure, or successful send resolves. A sibling
  draft in the same conversation keeps the Drafts-folder row visible.
- **Keychain access failures no longer masquerade as missing authorization** —
  locked or temporarily unavailable Keychain items remain retryable instead
  of marking the account for reauthorization. OAuth setup guidance now
  correctly explains Google Testing-mode's seven-day token lifetime. Database
  and OAuth-client secrets also fail closed instead of generating or sending
  replacement values after a transient read failure.
- **HTML mail no longer collapses when remote images are blocked** — blocked
  or failed `<img>` tags keep capped authored width/height (max 1200×2000) so
  table-based transactional layouts (e.g. 2FA) keep vertical structure under
  Ask policy; successful loads restore any author inline styles that were
  temporarily overridden (never wipe unrelated `style` props). Placeholders
  reflow proportionally to the reading-pane width on resize. Height tracking
  uses a ResizeObserver plus image load/error events instead of a fixed ~1.2s
  poll. Complete HTML documents keep author head styles; CSP/CSS are injected
  via an HTML-aware scanner that skips comments and raw-text elements and ends
  open tags only at unquoted `>` (so decoy `<!-- <head> -->` or
  `data-decoy=">"` cannot disable CSP). Ask-mode privacy is independently
  enforced by a WebKit content rule installed before navigation, with a trusted
  CSP wrapper as a fail-closed fallback. Fragments still wrap.
  Message cards gain a manual **Show plain text** control for the multipart
  alternative. Recycled WebViews tear down observers and script handlers.

### Added
- **Default email app** — Settings → General can make MishMail the system
  default for `mailto:` links (browsers and other apps open compose here).
  Registers the `mailto` URL scheme and prefills To/Cc/Bcc/subject/body.
  An expanded in-progress compose is not clobbered; the link opens when that
  draft is closed. Opening `.eml` / `message/rfc822` files is not supported yet.
- **Per-account snippet scope** — snippets default to all accounts; optionally
  limit a snippet to one or more mailboxes (Settings → Snippets editor, same
  per-account idea as Gmail filters). The compose `/` picker and Snippets
  panel only show snippets available for the current From account.
- **Draft saved status** — compose autosaves after you pause typing and shows
  Saving… / Draft saved in the footer (Notion Mail-style). Header ✕ / Esc still
  dismiss and keep the draft; the old footer "Close" label is gone. Send /
  Discard / undo-send use the live autosave draft id (no orphan Gmail drafts).
- **Inline reply** — Reply / Reply all / Continue draft for the open thread
  docks compose on the reading column so the conversation stays readable.
  New mail and Forward stay floating; **Pop out** promotes inline → card.
- **Thread focus (⌘↩)** — with a conversation selected (and compose not
  claiming Send), ⌘↩ fills the app with the reading pane. Esc exits focus.
  Toolbar: Focus Conversation. Documented on the `?` shortcuts sheet.

### Changed
- **Mark-as-read waits ~1s on open** — skimming the inbox with j/k or
  click-select no longer clears every unread badge on contact. Stay on a
  conversation for about a second (or press `u`) to mark read. **Archive
  (`e`) marks read immediately** so a quick archive does not leave the
  thread unread in All Mail.
- **Snippets settings list scrolls clearly** — list is height-constrained with
  always-visible scroll indicators and a “Scroll for more” fade when content
  overflows.
- **Design/AppIcon.svg** — source artwork updated to the MishMail apricot
  (no Perfect Mail checkmark badge). Shipping PNGs were already apricot.

### Changed
- **Taller inline reply compose** — card height 380→460; collapsed-quote body
  editor floor 120→180 so short replies get a real writing surface.

### Fixed
- **Message-card "…" hides plain `>` history** — quote collapse now treats a
  run of ≥2 `>`-prefixed lines to EOF (and peels a trailing `>` block above a
  later "On … wrote:") as the trail, so nested history without a bare
  attribution no longer stays always-visible. HTML without structured
  gmail_quote falls back to the plain-text head when collapsed. Heuristic
  tradeoff (documented in tests): multi-line trailing shell/docs snippets
  that look like `> cmd` collapse behind "…" too; single-line citations do not.
  CRLF bodies are normalized first (Swift treats `\r\n` as one Character).
- **Slash snippet picker ranking / stale rows** — `/bball` ranks exact and
  prefix name matches first, selection tracks snippet identity (not a recycled
  list index), and the picker re-scrolls when the query narrows so Enter and
  the highlighted row stay on the same snippet.
- **Snippet scope for removed accounts** — signed-out mailbox emails stay
  editable as removable “Removed account” rows (list shows a warning) so a
  solely-orphaned snippet isn’t stuck invisible with no UI path to fix it.
  Import reports unknown `accountIds` in the result string.
- **Delete under `is:unread` advances to the next thread** — opening an unread
  conversation pins it via read-state stickiness so the reading pane doesn't
  blank; trash/archive/spam now still remove the row optimistically so
  Gmail-style auto-advance lands on the next conversation instead of clearing
  selection. Undo under an unread filter re-pins the row so it reappears.
- **Keybinding overrides beat new defaults** — a stored rebind (e.g. archive →
  `x`) is not stolen by a newly added catalog default on the same key;
  colliding defaults are migrated onto a free key.
- **Collapsed quote height no longer leaves a dead gap** — HTML body measure
  uses visible child bottoms instead of `scrollHeight` (which often mirrored
  the WKWebView frame when content was shorter), so the "…" pill sits under
  the authored text.
- **Reply / reply-all / forward ignore draft messages everywhere** — shared
  `ForwardComposer.newestSentMessage` resolver used by keyboard `r`/`a`/`f`, the
  command palette, and the reading-pane toolbar (not toolbar-only).
- **Empty reply drafts no longer preview the quote trail** — quote-only bodies
  (reply opened, saved without typing) show the empty-draft state instead of
  dumping "On … wrote:" into the card.
- **Per-message Continue / Discard** — multi-draft threads edit/delete the card
  that was clicked, not always the newest draft in the thread.
- **Scroll-on-open anchors the newest sent message** — matches which card is
  expanded; drafts no longer steal the scroll position.
- **Date-section bucketing honors injected `now`** — `ThreadDateSections`
  no longer uses `Calendar.isDateInToday` / `isDateInYesterday` (wall clock),
  so pinned-time tests and any as-of grouping stay correct.
- **Send button no longer truncates to "Se…"** — the label is exempt from
  compression when the compose footer gets crowded.
- **Compose "Cancel" is now "Close"** — the button always saved your work as a
  draft (same as the header ✕); the label now says so. Trash remains the
  destructive discard.

### Changed
- **Schedule send uses the snooze picker** — the chevron next to Send opens
  the same natural-language date sheet as snoozing (type "tomorrow 9am",
  "mon", "aug 12", or pick a preset; fully keyboard-driven) instead of a menu
  plus calendar sheet. Past dates are filtered out.

### Added
- **Reply all button** — on multi-recipient messages (extra To/Cc beyond a
  plain reply), the reading pane shows Reply all next to Reply (toolbar,
  header icons, and message action bar). Keyboard `a` was already wired.
- **⌘↩ saves a snippet** — in Settings → Snippets create/edit, Cmd-Return
  saves (plain Return still inserts a newline in the body editor).
- **Multi-select** — `x` toggles a checkbox on the focused conversation
  (rebindable); row checkboxes (Notion-style, visible on hover or when any are
  selected); Shift-click a checkbox to select a range; bulk Archive / Trash /
  Star / Read-Unread / Spam via shortcut or the selection bar; Esc clears
  checks. Bulk mutations reload the list once.
- **Draft cards in the thread** — unsent Gmail drafts render as a dedicated
  card (orange "Draft" pill, "Not sent", left accent, compact authored
  preview without the quote trail). Continue / Discard sit on the card at the
  bottom of the conversation; a slim top banner offers Continue only on long
  threads (>3 messages) so short conversations aren't double-cued.

## [0.3.0] - 2026-07-11

### Added
- **Reading-pane ⋯ menu** — always multi-item: mark read/unread, snooze, mark
  as spam / not spam, block/unblock sender, open in Gmail (plus forward-all when
  multi-message). Spam shortcut `!` (rebindable in Settings → Keyboard shortcuts;
  toggles not-spam when already in Spam).
- **Matching Gmail filters under each message** — collapsible disclosure when a
  filter's criteria match; shared cache with Settings → Gmail filters. Best-effort
  local match (`OR`, unary `-term`, structured criteria).
- **Gmail web deep links** — `authuser=` with correct encoding (including `+` in
  addresses) for thread and filters-settings URLs.
- **Remote image policy** — Settings → Appearance: Ask each time (default),
  VIP senders, or Always. Load images click loads this message; the menu
  offers this conversation. Cleartext image URLs stay blocked either way.
- **Copy / Save thread as Markdown** — thread ⋯ menu: copy the conversation
  to the clipboard or save a `.md` file (bodies, Markdown links from HTML
  anchors, attachment filenames). Save failures alert and fall back to the
  clipboard.
- **Sponsorship** — README Support section, `.github/FUNDING.yml` (GitHub
  Sponsors + ETH), and a clickable "Support MishMail" line in the About panel.

### Notes
- **Report phishing** deliberately not shipped — no public Gmail API path; see
  `docs/plans/2026-07-11-report-phishing-deferred.md`.

### Fixed
- **Reply HTML matches Gmail** — untouched replies now send a multipart HTML
  alternative with a real `gmail_quote` / `gmail_attr` / nested `blockquote`
  and the original message's HTML inside (same pattern as forwards). Previously
  the plain `> ` quote trail was run through markdown, which flattened nested
  history, leaked literal `>` prefixes, and looked broken in Gmail and other
  clients. Quote matching uses a pinned date formatter; quoted HTML strips
  `cid:` images and document chrome (`style`/`html`/`head`) so the trail
  doesn't ship broken inline images or restyle the authored head. Scheduled
  sends hydrate the reply parent body (post-v24 off-row storage); reopened
  reply drafts recover the parent for In-Reply-To + HTML upgrade.
- **Own reply no longer bumps inbox position** — schema v25 adds
  `lastInboundDate` (nullable). Inbox / promotions / social / per-account
  inbox order by `COALESCE(lastInboundDate, lastDate)`; Sent, Drafts, search,
  and row timestamps keep `lastDate` = newest message. Date-section grouping
  ("Today" / "Yesterday" / …) uses the same activity key as the list sort, so
  a reply does not re-hoist a thread into "Today" under the default Group by
  Date view. "Remind if no reply" cancels only when `lastInboundDate`
  advances (own follow-ups on pure-outbound threads no longer clear the
  reminder).
- **Slash snippets mid-message** — caret-based detection so `/` works more
  than once and not only at the end of the body; settings rows open on click;
  safer programmatic body rewrites keep the caret in sync.

### Changed
- **Renamed to MishMail** — the app, bundle identifiers, Xcode project, targets,
  release artifacts, and GitHub repository references now use the MishMail name.
  The new bundle identifiers intentionally create fresh app containers and
  Keychain namespaces for this pre-1.0 rename.

### Also since 0.2.0
- **Compose markdown** — write `**bold**`, `*italic*`, `~~strike~~`, `` `code` ``,
  `#`/`##`/`###` headings, lists, `>` quotes, and `$math$` / `$$display$$` in the
  compose body. Live syntax highlighting, footer format buttons, and shortcuts
  (⌘B / ⌘I / ⌘⇧X / ⌘E / ⌘⇧M / ⌘⌥1–3 / …). Source stays plain-text markdown
  (drafts, snippets, slash picker unchanged); send attaches an HTML alternative
  so recipients see the formatting. Math is lightly prettified for email (no
  full LaTeX engine).
- **Compose hyperlinks (⌘K)** — select text in the compose body and press
  ⌘K (or the link button in the footer) to insert a Gmail-style link. Links
  are stored as markdown `[label](url)` in the plain-text editor and converted
  to real `<a href>` anchors on send; bare `https://…` URLs are auto-linked
  too. Outside compose, ⌘K still opens the command palette.
- **Forward all** — thread ⋮ menu packages every message in the conversation
  into one Gmail-style forward body (oldest first). Still starts a **new**
  conversation (no `threadId` / `In-Reply-To`), matching gmail.com and Notion
  Mail. Single-message Forward (`f`, message actions) is unchanged.
- **Forward composer copy** — banner says “Starts a new conversation” so the
  source thread is not expected to absorb the send.
- **Richer forward HTML** — untouched forward packages (single or all) upgrade
  to multipart HTML using each part’s original markup; plain text prefers the
  HTML-derived body so it matches the reading pane. Forward-all is matched
  before single-message at send (suffix-order fix). Unsent DRAFT rows are
  excluded from Forward all so they never leak to recipients.
- **⌘K links a selected URL immediately** — with a `https://…` URL selected
  in the compose body, ⌘K links it directly instead of opening the link
  sheet.
- **Drag to reorder accounts** — drag an account row in the inbox switcher
  to reorder it; the order persists across restarts. With 2+ accounts, each
  row shows a grip and a “Drag to reorder” caption so the affordance is
  discoverable.

### Fixed
- **Dark-mode inline highlighter strips** — Word / Google Docs / some campus
  mail wrap body copy in `<span style="background:#fff">` (or similar). Those
  pure-inline light fills paint per-line white fragment boxes over the dark
  reading pane (black-on-white “highlighter” bars). Strip the fill on
  `display:inline` light surfaces (and attribute-matched `span`/`font`/… on
  first paint, excluding self-declared `inline-block`/`inline-flex` pills) so
  force-light text sits on the chrome; keep block cards and CTAs as real
  light surfaces with dark text. Inline-tag exclusion uses `:not(:where(…))`
  so JS fg classes keep source-order override for dark-on-dark nested sections.
- **Dark-mode HTML contrast from effective background** — force-light text
  over dark chrome, dark text only where the nearest opaque fill is light
  (Notion Calendar white canvas, cream panels, sig cards). Nested dark
  sections inside a white wrapper (Google welcome mail, blue CTAs) get light
  text again instead of dark-on-black. A `WKUserScript` at document-end stamps
  per-element fg classes from computed `background-color`; attribute selectors
  remain a self-only first-paint fast path. (Solid fills only — light
  `background-image` over transparent color is still a known gap.)
- **⌘K self-link trims stuck punctuation** — linking a selection like
  `(foo.com)`, `foo.com.`, or `foo.com,` now links the URL itself instead of
  producing a broken `https://(foo.com)`-style href. Balanced parens inside a
  path (`…/path(1)`) are kept, and parens in hrefs are percent-encoded so the
  markdown link re-parses cleanly.
- **Expired/revoked sign-ins now prompt reauthorization** — when Google
  rejects a stored refresh token (`invalid_grant`) or none is stored, the
  affected account shows a warning icon and a "Reauthorize…" button in
  Settings → Accounts instead of a raw token-exchange error.
- **New snippets now appear in compose immediately** — the `/` picker and
  Snippets panel pick up newly created snippets right away, without
  restarting the app.
- **Promotions/Social no longer show spam or archived mail** — lists and
  sidebar badges now match gmail.com (inbox + category, excluding SPAM and
  trash). Added denormalized `inSpam` (schema v19); mark-as-spam updates
  labels/denorm like the blocklist. Sidebar unread uses local denorm counts
  only (Gmail `CATEGORY_*` label totals include spam/archived and are not
  merged on top).

## [0.2.0] - 2026-07-09

### Security
- **OAuth loopback hardening** — 5-minute timeout tears down the catcher if
  sign-in is abandoned; only `/oauth2/callback` (and bare `/`) is accepted;
  wrong-state probes are ignored instead of aborting a legitimate flow.
- **HTML CSP tightened** — `base-uri 'none'`, explicit `form-action` /
  `frame-src` / `object-src 'none'`; remote images are HTTPS-only when enabled.
- **Update verification** — "Update App" downloads the release zip, verifies
  published **SHA-256** (`SHA256SUMS` from `make release`), code signature,
  **Team ID** continuity, and **notarization** for Developer ID builds, then
  reveals the app in Finder; failed checks open the GitHub release page.
- **Remote Ollama opt-in** — non-loopback endpoints need an explicit Settings
  toggle (and HTTPS) before mail content is sent.
- **Distribution entitlements** — `make release` / `make install` switch to
  `MishMail.Distribution.entitlements` (library validation on) when
  `Config/Local.xcconfig` sets `DEVELOPMENT_TEAM`.
- **Risky attachment prompt** — Open warns before launching app/script/installer
  filenames (still quarantined for Gatekeeper).

### Added
- **Slash-trigger snippets** — type `/` in the compose body (Notion Mail-style)
  to pop a snippet picker; keep typing to filter, ↑/↓ to choose, Return to
  insert, Esc to dismiss. `⌘/` toggles the snippets panel.
- **Single-brace snippet variables** — `{first_name}` now works alongside
  `{{first_name}}`, plus new variables: `{my_name}` / `{my_first_name}` (the
  sending account) and `{bcc_name}` / `{bcc_first_name}` / `{bcc_email}` (the
  person a move-to-Bcc snippet moved out of To).
- **Snippet editor upgrades** — `{variables}` highlight live as you type
  (accent for ones the app fills, orange for fill-in-yourself prompts like
  `{key_point_1}`), and typing `{` pops an autocomplete of every variable.
- **Snippet import** — Settings → Snippets → Import… reads a JSON file
  (`[{"name", "body", "movesToBcc"}]`), skipping names you already have —
  an easy landing pad for a Notion Mail snippet export.
- **Move-to-Bcc snippets** — a per-snippet toggle for intro etiquette:
  inserting the snippet moves To (the introducer) to Bcc and promotes Cc to
  To, so "Thanks {bcc_first_name} for the intro! Hi {first_name}, …" fills in
  both people correctly. Marked with a "→ Bcc" badge in snippet lists.
- **Formatted forwards** — forwarding now uses a Gmail-style
  "---------- Forwarded message ---------" block and, when the quoted text is
  left untouched, sends a `multipart/alternative` message that carries the
  original HTML formatting alongside the plain text. Editing inside the quote
  falls back to plain text so the two versions never disagree. The original's
  attachments come along too (shown as removable chips; Send waits until
  they've downloaded).
- **Forward focuses To** — pressing the forward shortcut opens compose with the
  cursor in the To field, ready to type a recipient.
- **Drafts keep their attachments** — closing compose (save-as-draft) now
  uploads the attached files with the draft, and reopening a draft brings its
  attachments back as chips, so nothing is silently dropped on a re-save.
- **Drafts keep HTML formatting** — a forward saved as a draft stores the
  original's HTML alongside the plain text (it looks right in Gmail too), and
  any draft re-saved or sent with an unedited body keeps its stored HTML —
  including rich drafts started in Gmail on the web.
- **On-device AI triage** — "Sort Inbox with AI" (Cmd-K) classifies threads into
  local buckets (Reply needed / FYI / Newsletter / Receipt / Other) via Ollama;
  results show as row tags, a new "AI category" grouping, and persist in their
  own table. Nothing leaves the machine.
- **AI thread summaries** — a streamed, local TL;DR on longer threads.
- **AI drafting** now streams token-by-token and works for new mail and
  forwards, not just replies.
- **Richer search operators** — `to:`, `subject:`, `is:unread`/`is:read`,
  `is:starred`, `after:`/`before:` (dates) join the existing `from:`, `label:`,
  `has:attachment`.
- **Lossless saved views** — "Save as view" now captures the full filter set
  (to/cc/bcc, subject, date window, calendar, exclude modes), not just the
  handful the form exposed.
- **Snippet variables** — `{{first_name}}`, `{{name}}`, `{{email}}`, `{{date}}`
  fill from the first recipient on insert.
- **Command palette v2** — fuzzy matching and context actions on the selected
  thread (archive, trash, star, snooze, reply, label).
- **First-run onboarding** — a guided Google-setup wizard with deep links to the
  exact console pages and drag-and-drop of the downloaded `client_secret.json`.
- **Sender avatars** in the thread list; **non-modal error banner** replacing the
  blocking alert; subtle list-row animations; a `PMTheme` design-token seed.

### Security
- WKWebView now uses a **default-deny navigation policy**: only the initial
  document load and user-clicked links are allowed. Meta-refresh, form
  submission, redirects, and iframe loads in crafted email can no longer reach
  the network (which had defeated remote-image/tracking-pixel blocking) or
  replace the message body with a phishing page.
- HTML email renders in an **ephemeral (non-persistent) web data store**.
- Downloaded/opened **attachments are tagged with `com.apple.quarantine`** and
  namespaced by message id (no filename collisions).
- Keychain items (refresh tokens, DB key) now pin
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — device-bound, excluded
  from backups/migration.
- Ollama: refuses to send message content to a non-loopback endpoint over plain
  HTTP.
- OAuth: surfaces Google's actual error (e.g. `access_denied`) instead of a
  generic "malformed redirect".
- **Hardened Runtime** is enabled (engages when signed with a real identity).
- **Per-view ephemeral WKWebView store** — HTML email views no longer share a
  single data store; each new view gets its own non-persistent store (JS still
  off), so remote-image cookies/cache cannot bleed across messages. Recycled
  views clear the DOM before re-use.

### Performance
- **Lazy message bodies** — the reading pane opens on headers only and hydrates
  a body when its card expands (last message always hydrated). AI summary still
  pulls full bodies for the whole thread.
- **Label-only Gmail history** — label add/remove on already-cached messages
  applies as a local delta (one write transaction per batch) instead of a full
  `getMessage` download; unknown local messages still full-fetch.
- **Thread denorm columns** (schema v16) — `inSent` / `inDrafts` /
  `inPromotions` / `inSocial` / `fromEmail` keep sidebar counts, mailbox
  filters, and VIP/blocklist short-circuits off the main-thread list path.
  VIP and blocklist still match *any* message From (denorm is a positive
  short-circuit only), so a reply cannot drop Priority or skip a block.
- **Parallel multi-account sync** — each account's `SyncEngine` runs in its own
  task; MainActor reloads (threads, blocklist, contacts) run once at the end.
- **FTS trim** (schema v17) — `message_fts` indexes subject + fromHeader only;
  body search falls back to server search. Prefix indexes kept.

### Packaging / open source
- Added `LICENSE` (MIT), `CONTRIBUTING.md`, `SECURITY.md`, this changelog, and a
  GitHub Actions CI workflow (build + test on `macos-14`).
- Signing moved to `Config/Signing.xcconfig` with a portable ad-hoc default and
  an optional git-ignored `Local.xcconfig` for a personal team — the repo now
  builds for anyone without an Apple Developer account.
- `.gitignore` covers `.claude/`, `DerivedData/`, `xcuserdata/`, and the local
  signing override.

## [0.1.0]
- Initial local-first Gmail client: multi-account sync, unified inbox, saved
  views & live filters, keyboard-first navigation, compose with drafts,
  scheduled/undo send, snooze, follow-up reminders, snippets, command palette,
  full-text search, SQLCipher-encrypted cache, and optional on-device AI
  drafting via Ollama.
