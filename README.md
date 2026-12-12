# DreaMail

Gmail, as a real Mac app.

DreaMail is a native, local-first Gmail client for macOS. Fast,
keyboard-driven and private: your mail stays on your Mac and talks only to
Google. Free and open source.

![DreaMail inbox](docs/screenshots/hero-light.png)

- Built on the Gmail API
- No DreaMail server, no telemetry
- Encrypted on your Mac
- AI with the model you choose, off until you turn it on
- OpenPGP built in

Website: [dreamail-app.github.io](https://dreamail-app.github.io/)

## Get DreaMail

**Requirements:** macOS 27 or later on a Mac with Apple silicon, and a Gmail
or Google Workspace account.

1. Download `DreaMail-<version>.dmg` from the
   [latest release](https://github.com/dreamail-app/dreamail/releases/latest).
2. Open the DMG and drag **DreaMail** onto the **Applications** folder next
   to it. (The `.zip` in the same release works too: open it and drag
   **DreaMail.app** into **Applications**.)

   With [Homebrew](https://brew.sh), steps 1 and 2 are one command:
   `brew install --cask dreamail-app/tap/dreamail`. Step 3 applies too.
3. Open DreaMail. The release is not notarized by Apple, so the first time
   macOS says it cannot verify the app. Click **Done**, then open
   **System Settings → Privacy & Security**, scroll down and click
   **Open Anyway** next to the DreaMail message. Confirm, and DreaMail opens.
   You only do this once.

### Updates

DreaMail updates itself from this repository's
[GitHub releases](https://github.com/dreamail-app/dreamail/releases). It checks
about once a day; when a new version is out, an **Update app** button appears
at the bottom of the sidebar. You can also check now in **Settings →
Updates → Check for Updates**.

The update is downloaded, checked (SHA-256 checksum, code signature and the
same publisher as the app you run), installed over the old app, and
DreaMail restarts. The first update asks once for access to the folder
DreaMail is in (usually Applications).

### Try the demo first

On first launch, choose **Try demo inbox**: a fictional mailbox, no Google
account needed. Nothing syncs or sends, and you can leave it at any time.

## One-time Google setup (~5 minutes)

DreaMail connects to Gmail with your own free Google OAuth client. Your mail
goes only between your Mac and Google; nobody else, including the
DreaMail project, is in between. The welcome screen walks you through these
steps, with links to each page.

1. In the [Google Cloud console](https://console.cloud.google.com/), create a
   project (for example "DreaMail").
2. **APIs & Services → Library**: find **Gmail API** and click **Enable**.
3. **APIs & Services → OAuth consent screen**:
   - User type **External**. Fill in the app name and your e-mail address.
   - Under **Audience → Test users**, add every Google account you want to
     connect.
   - Google ends sign-ins after 7 days while the app is in **Testing**. For
     daily use, set **Publishing status → In production** if your account
     or Workspace policy allows it. Otherwise, sign in again every week.
4. **APIs & Services → Credentials → Create credentials → OAuth client ID**,
   application type **Desktop app**. Download the JSON file, or copy the
   Client ID and Client secret.
5. In DreaMail, drop the JSON file on the welcome screen or paste both
   values (later: **Settings → Google API**).
6. Click **Add Google Account…**. Your browser opens; sign in and allow
   access. Repeat for each account.

During sign-in Google shows **"Google hasn't verified this app"**. That is
expected for your own client: click **Advanced**, then **Continue**.
DreaMail never sees your password.

### Optional: Calendar, Contacts, Chat, Drive and OpenPGP

Each of these is connected per account in **Settings → Accounts**, with its
own consent. Each needs one more step in the same Google Cloud project:
enable its API under **APIs & Services → Library**, and add its scopes under
**OAuth consent screen → Data access → Add or remove scopes**.

| Feature | Enable | Scopes |
|---|---|---|
| Google Calendar | Google Calendar API | `calendar.events`, `calendar.events.freebusy`, `calendar.calendarlist.readonly` |
| Google Contacts | People API | `contacts`, `contacts.other.readonly` |
| Google Chat | Google Chat API | `chat.spaces.readonly`, `chat.messages.readonly`, `chat.messages.create`, `chat.messages`, `chat.messages.reactions`, `chat.memberships.readonly`, `chat.users.readstate` |
| Google Drive | Google Drive API | `drive` |
| OpenPGP sending | (nothing) | `https://mail.google.com/` |

All scopes except the last start with `https://www.googleapis.com/auth/`.

- **Google Chat** works with personal Gmail accounts (`@gmail.com`), not
  Workspace accounts. Sending messages and marking them read also needs the
  **Google Chat API → Configuration** page filled in (app name, avatar URL,
  description).
- **Google Drive** (Add to Drive, Organize, Insert files using Drive,
  sharing a linked file at Send, files over 25 MB): DreaMail asks for this
  permission the first time you use Drive from an account, not in
  Settings. `drive` is a restricted scope; with your own OAuth client it
  needs no Google verification.
- **OpenPGP:** DreaMail asks for this permission only for an account that
  sends signed or encrypted mail (at the first such send, or from
  **Settings → OpenPGP keys**).

## Features

### Your Gmail, the way it works on the web

DreaMail is not a generic IMAP client. It speaks Gmail's own API, so labels,
categories, threads, filters and search work as they do in Gmail, inside a
window that behaves like the Mac.

![DreaMail reading pane](docs/screenshots/reading-pane.png)

**Read without losing your place.** A reading pane next to the list, or the
whole window for one conversation. Light and dark, as your Mac is.

- Several accounts, together in one inbox or one at a time
- Gmail's keyboard shortcuts and a command palette (⌘K)
- Full-text search, also offline
- Filters you can see: combine categories, labels, unread or archived in one
  row above the list, and save the result as a view
- Snooze and reminders
- React to a message with an emoji, as in Gmail

![DreaMail composer](docs/screenshots/compose.png)

**Write, schedule, take it back.** The composer opens over your inbox.

- Undo send and scheduled send
- Snippets with variables, signatures, attachments
- Drafts that stay in sync with Gmail

### AI assistant, with the model you choose

Write, rewrite, summarise and ask about your mail. Run it on your Mac with
[Ollama](https://ollama.com), or connect a provider you already use with your
own key: Claude, ChatGPT, Gemini, Grok, OpenRouter, or a custom endpoint.

- **Help me write:** describe the message and get a draft. Refine it with
  Polish, Formalize, Friendly, Shorten, Elaborate or your own instruction,
  with Undo between versions.
- **Suggestions as you type:** grey text after the cursor, as in Gmail's
  Smart Compose. Press Tab to accept. Off until you turn it on.
- **Summaries** of long threads in a few lines.
- **Ask AI:** ask questions about your mail and get answers with the
  conversations they come from.
- **Triage:** sorting suggestions for your inbox.

AI is off until you turn it on in **Settings → AI**. With Ollama nothing
leaves your Mac. With a hosted provider, only the text needed for the task
goes to it, with your key, stored in the Keychain. Automatic sorting only
ever uses a model on your Mac. Google Chat and Contacts data never reaches
the AI. With Calendar on, Ask AI sees only free/busy times and calendar
names, never event details. A built-in MCP server lets AI apps such as
Claude work with your mail; it never sees the text of OpenPGP-encrypted
mail, and other mail is shared with the apps you connect.

### More than mail

| Google Calendar | Google Contacts |
|---|---|
| ![DreaMail Google Calendar panel](docs/screenshots/calendar-panel.png) | ![DreaMail contacts panel](docs/screenshots/contacts-panel.png) |
| **Google Chat** | **Dark appearance** |
| ![DreaMail Google Chat panel](docs/screenshots/chat-panel.png) | ![DreaMail inbox in dark appearance](docs/screenshots/hero-dark.png) |

- **Google Calendar:** a side panel for your day. Create and edit events,
  and answer invitations from the message.
- **Google Contacts:** your contacts and "Other contacts", with their photos,
  in address suggestions and in a Contacts panel.
- **Google Chat:** conversations and spaces in a panel next to your mail,
  with reactions, photos, files and link previews.

### OpenPGP: signed and encrypted mail, without plugins

OpenPGP is built in, on [rPGP](https://github.com/rpgp/rpgp), a modern
library written in Rust. Your private keys stay in the macOS Keychain.

- **Read:** encrypted messages are decrypted on your Mac. Signatures are
  verified and shown with a badge, and with a seal in the message list.
- **Sign and encrypt** from the composer, with a default per account.
  Standard PGP/MIME that other OpenPGP apps read.
- **Your keys:** generate a key (a backup is required) or import yours and
  your contacts' public keys. Export your public key to share it.
- **Signatures that still verify:** Gmail's API rewrites messages on
  delivery, which breaks signatures. So signed and encrypted mail goes out
  through Gmail's own SMTP server, untouched.
- **Modern cryptography only:** Ed25519 and P-256 signing keys and the
  current encryption format (SEIPD v2). Old, weak algorithms are refused.
  Encrypted drafts are kept only on your Mac.

### Private by construction

There is nothing in between: your Mac talks to Google, and that's it. No
DreaMail server, no analytics, no trackers.

- **Encrypted on disk:** the local copy is encrypted, with its key in the
  macOS Keychain. What leaves the local copy (mail Gmail has deleted, a
  removed account) is overwritten, not just hidden. Trash works as in
  Gmail; see [SECURITY.md](SECURITY.md) for the limits.
- **Your own Google sign-in:** OAuth with PKCE. DreaMail never sees your
  password; tokens stay in this Mac's Keychain.
- **Safe HTML mail:** scripts off, a strict content policy, attachments
  under macOS's safety checks.
- **Remote images** load when you open a message, as in Gmail. To ask each
  time instead, choose **Settings → Appearance → Load remote images**.

Read the [privacy policy](https://dreamail-app.github.io/privacy.html), and
[SECURITY.md](SECURITY.md) to report a vulnerability.

## Keyboard shortcuts

The defaults are Gmail's. Press **?** in the app for the full list, and
change single-key shortcuts in **Settings → Keyboard shortcuts**.

| Key | Action | Key | Action |
|---|---|---|---|
| j / k | Next / previous conversation | r / a / f | Reply / reply all / forward |
| o or Return | Open conversation | c | Compose |
| u | Back to the list | e | Archive |
| x | Select | # | Delete |
| s | Star | b | Snooze |
| l / v | Label / move to | z | Undo |
| / | Search | ⌘K | Command palette |

## Questions

**Does DreaMail read my mail?** No. There is no DreaMail server: the app on
your Mac talks directly to Google. Nothing is sent to the project or its
developers.

**Does it work with accounts other than Gmail?** No. DreaMail is built for
Gmail and Google Workspace accounts, through the Gmail API.

**Is it free?** Yes. DreaMail is open source under the MIT licence.

**Why does Google say the app is not verified?** Each user connects DreaMail
with their own free Google OAuth client, which Google does not verify. It is
expected during setup: choose **Advanced**, then **Continue**.

**Why does macOS say it cannot verify DreaMail?** The release is signed but
not notarized by Apple. Allow it once in **System Settings → Privacy &
Security → Open Anyway** (see [Get DreaMail](#get-dreamail)).

**Does the AI send my mail somewhere?** Only if you turn it on and choose a
hosted provider. By default it is off, or it can use a model running on your
Mac. Automatic sorting never uses a cloud provider.

## Build from source

For developers. Needs Xcode 27 on macOS 27 or later, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make demo     # build and open the Debug app on the fictional demo inbox
make build    # generate the Xcode project and build, without launching
make test     # unit tests
make run      # build and open the Debug app with your real accounts
make install  # build Release and install it in /Applications
```

`make run` and `make install` need a stable signing identity; `make
signing-doctor` explains how to set one up with a free Apple account. A
build from source has no update channel, and AI, OpenPGP, Calendar and Chat
are off unless you turn them on in `Config/Local.xcconfig` (see
`Config/Signing.xcconfig`). `make install` turns them on. See
[CONTRIBUTING.md](CONTRIBUTING.md) and [docs/RELEASING.md](docs/RELEASING.md).

## Support DreaMail

DreaMail is free and open source, with no ads and no tracking. If it is
useful to you, you can [sponsor it on GitHub](https://github.com/sponsors/bateman),
[support it on Patreon](https://patreon.com/DreaMail) or
[buy me a coffee](https://buymeacoffee.com/bateman).

<p>
  <a href="https://github.com/sponsors/bateman"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/support/sponsor-github-dark.png"><img src="docs/support/sponsor-github-light.png" alt="Sponsor on GitHub" height="40"></picture></a>
  <a href="https://patreon.com/DreaMail"><img src="docs/support/support-patreon.png" alt="Support on Patreon" height="40"></a>
  <a href="https://buymeacoffee.com/bateman"><img src="docs/support/buy-me-a-coffee.png" alt="Buy me a coffee" height="40"></a>
</p>

## Credits

DreaMail contains code from [MishMail](https://github.com/ronboger/mishmail).
Returning freed memory to macOS after peaks follows the design of
[Nimbra](https://github.com/nimbra-mail/desktop) (MIT, Copyright (c) 2026 Luan Gjokaj).

Gmail, Google Chat, Google Calendar and Google Contacts are trademarks of
Google LLC. DreaMail is not affiliated with Google.
