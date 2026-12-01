# Analysis: integrating OpenPGP signing and encryption in the client

Status: analysis, 29 November 2026. No decision taken: the proposals need the
owner's approval (scope C of DEC-045 has not started).

Legend used throughout:

- **[V]** verified in the code or documents of the two repositories, with the
  file named;
- **[A]** assumed: behaviour of other clients from memory, not re-checked
  today, or a consequence inferred and not tested;
- **[P]** proposal of this document.

Example addresses: `example.com` only.

## 1. Summary

1. **[V]** The library `bateman/dreamail-openpgp` on its `main` (`f7b3155`,
   PR #14 of 29/11) can already generate keys, sign, encrypt and
   sign+encrypt. **It is not released yet**: DreaMail pins `v0.2.0`
   (`b87eb51`), which can only verify, decrypt and import. Mandatory first
   step: release `v0.3.0` of the library and move the pin with the
   "Integrate dreamail-openpgp" workflow.
2. **[V]** The outbound policy is deliberately strict: it signs only with
   native Ed25519 or P-256 subkeys protected with Argon2id; it encrypts only
   to certificates that advertise SEIPD v2 and AES-GCM, with X25519 or P-256
   subkeys. **[A]** As a result, typical GnuPG 2.4 keys (legacy EdDSA, legacy
   Curve25519, RSA, LibrePGP's OCB preference) can neither sign nor receive
   encrypted mail from DreaMail today. This is the main limit, and the user
   must be told plainly, not through a generic error.
3. **[P]** As Gmail does: everything off by default; enabled per account in
   Settings; in the compose window two toggles (sign, encrypt) and a padlock
   next to the recipients that says, before sending, who will be able to
   read the encrypted message. Never a cleartext send after an error.
4. **[P]** In reading, keep the model already built (`PGPIndicator`,
   `PGPDisplay`): indicator next to the sender with details on click; add
   only an icon in the list, computed without decrypting.
5. **[P]** One library release and eleven small client PRs, in order; the
   first is only the pin change.

## 2. The library: what it has and what it lacks

### 2.1 Recent history [V]

| Commit / tag | Date | Content |
|---|---|---|
| `v0.1.0` (`adad8a1`) | 25/11 | Verification, decryption, import |
| `v0.1.1` (`4c66295`) | 25/11 | Decryption of GnuPG 2.4's OCB packet (type 20) |
| `v0.2.0` (`b87eb51`) | 25/11 | Rename to DreaMail only (`dm_pgp_*`). **Current pin** |
| #11, #12 | 26–28/11 | Automated rPGP upgrades, releases with build provenance attestation |
| #14 (`f7b3155`) | 29/11 | Outbound API (policy v1) and fixes from two audits (Ponytail and security) |

Sources: the library's `git log`, `README.md`, `docs/OUTBOUND.md`,
`docs/audits/2026-11-29/REPORT.md`; in the client `project.yml` and
`docs/DEPENDENCIES.md`.

### 2.2 Public API (`rust/include/dreamail_rpgp.h`) [V]

Inbound (already used by `RPGPEngine.swift`):
`dm_pgp_verify_detached`, `dm_pgp_verify_cleartext`, `dm_pgp_decrypt`,
`dm_pgp_inspect_keys`, `dm_pgp_import_public`, `dm_pgp_import_secret`,
`dm_pgp_free`.

Outbound (only on `main`, not in the pinned binary):

| Function | What it does |
|---|---|
| `dm_pgp_capabilities()` | Policy, profiles, limits and **recommended client defaults** (see 2.3) |
| `dm_pgp_generate_key(options, passphrase, now)` | v6 key: certification-only Ed25519 primary, Ed25519 signing subkey, X25519 encryption subkey (profile `modern`; `nist_curves` uses P-256). Returns public key, secret key (Argon2id 64 MiB, AES-256-GCM) and a **revocation certificate**. Two-year expiry by default, ten at most |
| `dm_pgp_sign_detached(data, certs, secret, passphrase, options, now)` | Detached SHA-256 signature over the given bytes, without normalization: for PGP/MIME the client passes the canonical MIME entity |
| `dm_pgp_plan_encryption(certs, options, now)` | Says, **without encrypting**, whether each chosen recipient is usable, with which subkey and which cipher; an error if even one is not |
| `dm_pgp_encrypt(...)` | SEIPD v2, AES-256-GCM (AES-128 only if it is the strongest common one), no compression, always to the sender too |
| `dm_pgp_sign_encrypt(...)` | Signature inside the encryption (not a detached signature next to the ciphertext) |

Outbound errors: `invalid_options`, `policy_violation`, `key_expired`,
`key_revoked`, `no_signing_key`, `no_encryption_key`, `bad_passphrase`,
`passphrase_required`, `recipient_key_not_accepted`, `no_common_algorithm`,
`randomness_unavailable`, `too_large`, `malformed`, `no_secret_key`,
`internal`. No unencrypted retry.

### 2.3 Defaults the library recommends to the client [V]

From `capabilities().client_defaults` (`rust/src/engine/outbound.rs:101`):
signing and encryption off until configured; "always sign" only as an
explicit choice; signing on when encryption is requested; encrypt to self
too; PGP/MIME; public key neither attached nor published; passphrase cached
in memory for 5 minutes.

`docs/OUTBOUND.md` leaves to the client: Keychain, MIME, network,
address-to-key trust, **separately encrypted copies for Bcc**, draft
storage, and the rule never to send a protected message in cleartext after
an error.

### 2.4 Limits and known issues

| Limit | Source | Effect on the client |
|---|---|---|
| Signs only with **native** Ed25519/P-256 subkeys, never with the primary, never RSA or legacy EdDSA | [V] `OUTBOUND.md` | [A] Keys imported from GnuPG do not sign |
| Signs only with keys protected by Argon2id (64 MiB, 3 passes, 1–4 lanes, AES-256-GCM); otherwise `policy_violation` before the passphrase is tried | [V] `OUTBOUND.md` | [A] A GnuPG key (iterated S2K + CFB) does not sign even if its algorithm were fine. A "re-protect" function is needed, which the library lacks |
| Encrypts only to certificates with the SEIPD v2 feature and an AES-GCM preference | [V] `outbound.rs:720` | [A] Most v4 keys in circulation give `no_common_algorithm`: encryption works between DreaMail users and with RFC 9580 clients (OpenPGP.js 6, recent Sequoia), to be qualified version by version |
| No certificate merging (updates, renewals) | [V] `OUTBOUND.md`, DEC-064 | A renewed key must be deleted and imported again; the encryption plan rejects duplicates |
| No network: no WKD, keys.openpgp.org, Autocrypt | [V] `OUTBOUND.md` | Recipients' keys come only by manual import (scope D) |
| No protected headers (encrypted subject) | [V] absent from the API | The subject travels in cleartext: say so in compose |
| No passphrase change, no secret-key export | [V] absent from the API | The backup must be made at generation (the library returns the bytes only once) |
| Web of trust and designated revokers not evaluated | [V] `README.md` | Trust only by manual fingerprint confirmation (DEC-064) |
| An old message signed by a key that has since expired reads `key_not_valid` | [V] `README.md` | Reading shows "key expired" also for signatures made while it was valid |
| rPGP 0.21.1 rejects about 1 Ed25519 key in 256 (seed starting with `0x00`); `RPGPLinkedTests` unstable in 1.2 % of runs | [V] `docs/passaggio-orchestratore.md:202` | [A] Not verified whether it also hits `dm_pgp_generate_key`: if so, one generation in 256 fails (or produces a key that cannot be read back). The fix belongs in the library (write access) and reporting it to rPGP needs the owner's yes |
| Underflow in `aead_setup_rfc9580` on an unknown AEAD octet | [V] DEC-068, `README.md` | Already mapped to `not_integrity_protected`; no client work |
| Signature packets directly inside the encrypted packet bounded only by the 48 MiB input (≈1.5 GB and 4 s at the limit) | [V] `REPORT.md` | Decrypt off the main thread (already so) and with a time limit in the interface |
| Accepted advisories RUSTSEC-2023-0071, RUSTSEC-2026-0387 (timing side channels) | [V] DEC-051 | Unchanged |
| Synchronous, slow calls (Argon2id 64 MiB) | [V] `OUTBOUND.md` | Never on the main thread or the cooperative pool; cancelling a `Task` does not stop the call |
| The 29/11 audit is "partial": the final independent verification is not complete | [V] `REPORT.md` | To be closed before encryption is called done |

## 3. How DreaMail uses the library today [V]

- **Pin**: `project.yml:33` → `b87eb51` (`v0.2.0`); table and procedure in
  `docs/DEPENDENCIES.md` ("OpenPGP library").
- **Build switch** `DREAMAIL_PGP` (`PGP/PGPFeatures.swift`): off in the
  shipped build; off, nothing of OpenPGP runs and Settings has no pane. The
  library is linked anyway (DEC-060).
- **Seam** `OpenPGPEngine` (`PGP/OpenPGPEngine.swift`): scope B only
  (verify, decrypt, import, list, delete). Its comment already says scope C
  adds signing, encryption and generation.
- **Keys** (`PGP/PGPKeyStore.swift`): table `pgpKey` (v62) per account,
  certificate in the encrypted database, secret half in the login Keychain
  (service `<bundle>.openpgp`, item `secretKey:<FINGERPRINT>:<account>`, not
  synchronizable), passphrase in memory only per account, cleared on quit,
  screen lock, sleep, deletion of key or account (DEC-019).
- **Settings → OpenPGP keys** (`UI/PGPKeySettings.swift`): account picker,
  "Import public key…", "Import your secret key…", confirmation sheet with
  fingerprint, unverified addresses and a warning when an address already
  belongs to another key (DEC-064), deletion.
- **Reading** (`PGP/PGPInspection.swift`, `PGPSecurity.swift`,
  `PGPDisplay.swift`, `UI/PGPMessageViews.swift`, `ThreadDetailView.swift:2549`):
  indicator next to the sender (`PGPIndicatorButton`) with a details
  popover; a decrypted or signed message renders like any other (its HTML
  part, only from the decrypted or signed entity, through the same
  renderer, CSP and link handling; its text part for "Show plain text" and
  for replies); remote images blocked for the whole of an encrypted message and under a
  valid signature (not covered by it); encrypted parts inside a larger message
  decrypted only on request (EFAIL); every decryption failure with the same
  text ("This message could not be decrypted."), while a message waiting
  for the passphrase has a neutral lock ("Encrypted — enter your passphrase
  to read it"; no secret key stays the uniform failure, DEC-064); PGP/MIME structural parts (`signature.asc`,
  `encrypted.asc`) are never attachments; signed mark only when the
  signed address is the one shown as sender (`PGPDisplay.bound`).
- **Outside the view**: decrypted text does not go to the search index, AI
  context, notifications or server drafts (`PGPRenderPolicy`).
- **Compose**: no OpenPGP code. `MailStore.send`
  (`App/MailStore+Compose.swift:542`) builds the message with
  `MIMEBuilder.build` (`Gmail/MessageParsing.swift:1393`, `Bcc:` in the sent
  text) and hands it to Gmail's `messages.send` (later finding: that call
  rewrites the MIME on delivery, so OpenPGP messages now go through Gmail's
  SMTP server instead, DEC-104). "Undo send" (10 s) and
  scheduled send keep body and recipients in the `scheduledSend` table of
  the encrypted database. Drafts are saved to Gmail (`saveDraft`).
- **Message list**: no OpenPGP icon.

## 4. Enabling per account

### 4.1 Switches [P]

- The build switch stays until scope C has been tried on the owner's Mac;
  then it becomes a per-account preference, not a global one.
- Settings → "OpenPGP" (rename of the "OpenPGP keys" pane), per account as
  today: section **"End-to-end encryption"** with
  - "Your key": none / fingerprint, validity, expiry, "Generate…",
    "Import…", "Back up…" (only at generation, see below), "Revoke…";
  - "Sign messages by default" (off);
  - "Encrypt messages by default when possible" (off);
  - "Public keys of others" (the current list).
- Gmail has no OpenPGP; with S/MIME the administrator turns it on and
  encryption happens on its own when every recipient has a certificate [A].
  Here there is no administrator, so the user turns it on, per account; the
  "automatic when possible" behaviour becomes the preference "Encrypt … when
  possible", off as the library recommends.

### 4.2 Keys per account and per identity [P]

- One personal key per sending address ("Send mail as"), not only per
  account: the library signs for `sender_fingerprint`, and the signed mark
  on the other side counts only if the user ID holds the `From` address.
  Default: one key for the primary address; aliases use it only if the key
  has a user ID for them, otherwise signing is off for that `From`, with the
  explanation.
- Schema: a column `isDefaultForAddress TEXT NULL` on `pgpKey` (new
  migration), or a table `pgpIdentity(accountId, address, fingerprint)`.
  The table is preferable: one address, one key, no ambiguity.

### 4.3 Generation [P]

- Profile `modern`; `nist_curves` only in an "Advanced" menu.
- User ID `Name <address>` from the sending identity; two-year expiry (the
  library's default), with a reminder 30 days before.
- Passphrase required (the library refuses an empty one), with
  confirmation; `Data`, never `String` where it can be avoided.
- Before the key can be used: **backup saved** (protected secret key and
  revocation certificate, in a file the user picks with `NSSavePanel`) and
  Keychain write; only then the `pgpKey` row (same order as
  `addSecretKeysLocked`). Without a backup the generation can be cancelled
  but not completed: the library does not export the secret key later.
- Retry once, transparently, if generation fails with
  `internal`/`malformed`, until the `0x00` defect is understood [A].

### 4.4 Importing existing keys [P]

- Today's import stays. In addition, after a secret import, `inspect_keys`
  says whether the key can sign and encrypt outbound (the library reports
  outbound usability). If not: explicit text, for example "This key can
  decrypt mail, but DreaMail can't sign or encrypt with it: it uses an older
  format. Generate a new key to send protected mail." Never a silent error
  at send time.
- Proposed library work (not essential): a function that re-protects an
  imported key with Argon2id; it does not solve legacy algorithms.

### 4.5 Keychain and passphrase [V]+[P]

- [V] The Keychain already fits generated keys: same item, same service,
  same cleanup.
- [P] Passphrase cache: today it lasts until screen lock or quit; the
  library recommends 5 minutes. Proposal: 5 minutes from last use for
  **signing**, unchanged for reading (changing reading is the owner's
  decision, already taken the other way).
- [P] The revocation certificate does not go in the Keychain: only in the
  user's backup file (whoever steals the Mac must not be able to revoke).

## 5. Sign, encrypt, both

### 5.1 Possible choices [P]

| State | When | Format |
|---|---|---|
| None | default | as today |
| Sign only | "Sign" toggle | PGP/MIME `multipart/signed` (RFC 3156) |
| Sign and encrypt | "Encrypt" toggle (also turns on "Sign", as the library recommends) | `multipart/encrypted` with `dm_pgp_sign_encrypt` |
| Encrypt only | "Sign" turned off by hand after "Encrypt" | `multipart/encrypted` with `dm_pgp_encrypt`; discouraged, offered only as an explicit choice |

- Per-message default = the account's preferences (4.1).
- **Reply** to an encrypted message: "Encrypt" on and not turned off without
  confirmation ("The message you're replying to was encrypted. Send your
  reply unencrypted?"), as Thunderbird and Proton do [A]. Reply to a signed
  message: "Sign" on if the account has a key.
- **Forward** of an encrypted message: same constraint; the quoted text is
  the decrypted text, so it goes only in the encrypted body, never in the
  HTML alternative rebuilt from Gmail (`htmlAlternative` must not read the
  original message's `bodyHTML`, which holds the armor).

### 5.2 Recipients without a key [P]

- Before sending, at each change of recipients (debounced),
  `dm_pgp_plan_encryption` for each: who is "ready", who is not and why (no
  key, key expired/revoked, unsupported format).
- With "Encrypt" on and a recipient not ready, "Send" is disabled and the
  message says who is missing, with two actions: "Remove recipient" and
  "Import key…". No automatic "Send unencrypted"; turning "Encrypt" off is a
  separate user gesture. Gmail S/MIME instead falls back silently to TLS
  when a certificate is missing [A]: this differs on purpose, because the
  library forbids cleartext sends after an error and the user asked for
  encryption explicitly. To be recorded as a decision.
- **Bcc**: one separately encrypted copy per Bcc recipient (Bcc recipients
  must not appear among the recipients of the To/Cc encrypted packet), as
  `OUTBOUND.md` requires. Several `messages.send` calls, a different
  `Message-ID` per copy; scheduled send and "Undo send" treat them as one
  group. In a first version it is simpler to **refuse Bcc with "Encrypt"**
  and say so; the separate copy comes later.
- Trust: a recipient is "ready" only if their key is in the account's store
  and was confirmed by the user at import (DEC-064). No key taken from an
  attachment or from Autocrypt without confirmation.

### 5.3 Attachments [P]

- PGP/MIME encrypts the whole MIME tree, attachments included: no extra work
  beyond the limit. Library limit: 32 MiB of plaintext (`max_payload`);
  Gmail accepts 25 MB per message [A], so the practical limit stays Gmail's,
  but armor adds ~35 %: with "Encrypt" the size check must be done on the
  armored message.
- Large attachments as Drive links: not encrypted; with "Encrypt" on the
  Drive link must not be offered (or the user is told the file is not
  encrypted).
- In reading, attachments inside an encrypted message are not listed today
  ([V] `piano-sviluppo.md`, C-55): a dedicated PR is needed (saved on
  request, never auto-previewed, never cached on disk).

### 5.4 PGP/MIME or inline [P]

- PGP/MIME only when sending (the library's default, and Thunderbird's [A]).
  Inline (`BEGIN PGP MESSAGE` in the body) is not generated: it covers no
  attachments, HTML or charsets. In reading it stays supported as it is.
- Body: for signing, the `multipart/alternative` entity (text + HTML) signed
  exactly as built, CRLF, 7bit or quoted-printable (RFC 3156 forbids 8bit in
  the signed part); `MIMEBuilder` must be split into "build the entity" and
  "build the outer headers". For encryption, the complete inner entity;
  minimal outer headers.
- Subject: in cleartext (no protected headers in the library). Text under
  the subject line when "Encrypt" is on: "The subject is not encrypted."

## 6. Compose window

### 6.1 Controls and placement [P]

- Two icon buttons in the bottom bar, left of "Send", in the style of
  `footerButton`: `checkmark.seal` "Sign" and `lock` "Encrypt", filled when
  on. New cases in `ComposeToolbarItem` (hideable like the others), shown
  only if the account has a usable key.
- **Padlock on the recipients row**, right of "To", as in Gmail S/MIME [A]:
  grey (not encrypted), green (all ready), red (encryption requested, someone
  not ready). Click: popover listing each recipient (ready / no key / key
  expired / unsupported format) with "Import key…" buttons. Each chip
  without a key shows a small mark when "Encrypt" is on, as Proton does [A].
- Apple Mail puts the two buttons next to "From" [A]; Thunderbird in the
  toolbar with a drop-down [A]. The bottom bar is chosen here because that
  is where DreaMail already keeps its tools, as Gmail does.

### 6.2 Keyboard [P]

- ⌥⌘S "Sign" and ⌥⌘E "Encrypt" (Thunderbird uses similar shortcuts [A]);
  to be checked against `KeyBindings.swift` before fixing them. Items in the
  "Message" menu with the same shortcuts, for VoiceOver, and accessibility
  labels ("Sign: on").

### 6.3 State shown before sending [P]

- One line above the bar, only when a toggle is on:
  "Signed with your key 1A2B…" / "Encrypted to 3 recipients and you" /
  "Can't encrypt: no key for bob@example.com".
- "Send" and ⌘↩ disabled while the state is red.
- At the first signed send of a session, the passphrase is asked in a sheet
  over the compose window; signing happens **before** the "Undo send" timer
  starts.

### 6.4 Errors [P]

| Library error | Text | Action |
|---|---|---|
| `bad_passphrase`, `passphrase_required` | "That passphrase didn't unlock your key." | Asks again |
| `key_expired`, `key_revoked`, `no_signing_key` | "Your key can't sign: it has expired / was revoked." | "Open OpenPGP settings" |
| `recipient_key_not_accepted`, `no_common_algorithm`, `no_encryption_key` | "Can't encrypt to bob@example.com: no usable key." | Back to the padlock popover |
| `too_large` | "Too large to encrypt (32 MB limit)." | — |
| `randomness_unavailable`, `internal`, `malformed` | "DreaMail couldn't protect this message. It was not sent." | The message stays in the window |

In no case does the message leave without the protection requested.

### 6.5 Drafts [P]

- With "Encrypt" on, the draft **does not go to Gmail in cleartext**.
  Options:
  1. local-only draft (encrypted database table, like `scheduledSend`) —
     this is scope C as already written in the plan ("encrypted drafts,
     local only");
  2. draft on Gmail encrypted to self (Thunderbird does this by default
     [A]); shown in Gmail web as unreadable armor.
  Proposal: (1), with a "Saved on this Mac only" label next to the save
  status. It is simpler and consistent with "decrypted text does not go into
  a server draft". Effect: the draft is not seen on other devices; say so.
- Turning "Encrypt" on for a draft already saved on Gmail: the server draft
  is deleted (DEC-019) and work continues locally.
- With "Sign" only, the draft stays on Gmail in cleartext as today; signing
  happens at send.
- "Undo send" and scheduled send: should the **already signed/encrypted**
  message be stored in `scheduledSend`? Today the row holds the cleartext
  body and the MIME is built at send time. Proposal: for protected messages
  store the final (encrypted) raw message and not the body; then a scheduled
  send needs no passphrase later and keeps no cleartext on disk. Needs a
  `rawMessage BLOB NULL` column (migration).

### 6.6 Reply and forward of encrypted mail [P]

- The quoted text comes from the decrypted reading (`PGPCenter.Reading`),
  not from `Message.bodyText` (which is armor); this needs an explicit
  access path, forbidden today outside the view: to be added to the list of
  controlled entry points (the test that limits who reaches into `PGP/`).
- The decrypted quote does not go to the search index or the AI context.
- AI features ("AI draft") disabled when "Encrypt" is on.

## 7. State in the reading pane and the list

### 7.1 What others do [A]

| Client | Where | How |
|---|---|---|
| Gmail web (S/MIME) | "Show details" under the sender | "signed-by:" and "security:" rows with a padlock: grey "Standard encryption (TLS)", green "Enhanced encryption (S/MIME)"; red "did not encrypt"; no badge in the list |
| Apple Mail (S/MIME) | Message header | "Security: Signed, Encrypted" with seal and padlock; yellow warning if the certificate is not trusted |
| Thunderbird | "OpenPGP" button in the header | Padlock and seal, with a green/yellow/red dot or "?"; click: window with signature and encryption status and "View signer key" |
| Proton | Next to the sender and in the list | Blue padlock (Proton E2E), green (PGP); check mark if the key is pinned; triangle if the signature does not verify |

### 7.2 Proposal for the message view [V]+[P]

Keep what exists ([V] `PGPDisplay.summary`, `PGPMessageViews.color`):
indicator next to the sender, one line of text, SF Symbol icon, details on
click with the fingerprint in groups of four and the notice "User IDs are
stated by the key; nobody has verified them". Gmail is the reference: no
coloured bands across the message, only the indicator.

| State | Icon | Tone | Text (existing) |
|---|---|---|---|
| Valid signature | `checkmark.seal.fill` | positive | "Body signed by a@example.com" |
| Encrypted | `lock.fill` | positive | "Encrypted" |
| Encrypted and signed | `lock.fill` | positive | "Encrypted, body signed by a@example.com" |
| Invalid signature | `xmark.seal.fill` | error | "Invalid signature" |
| Unknown key | `questionmark.circle` | neutral | "Can't verify the signature: unknown key" |
| Key expired/revoked | `exclamationmark.triangle.fill` | warning | "Signed with an expired or revoked key" |
| Signed by someone else | `exclamationmark.triangle.fill` | warning | "Signed, but not by the sender" |
| Only part signed/encrypted | `exclamationmark.triangle.fill` | warning | "Only part of this message is …" |
| Decryption failed | `lock.slash` | error | "This message could not be decrypted" |

Small proposed changes:

- Separate "Key expired" from "Key revoked" in the short line too (today it
  is one): a revocation is more serious than an expiry. [P]
- For "Unknown key": an "Import key…" button in the popover. [P]
- For "Key expired": the note "The key may have been valid when the message
  was signed; DreaMail can't tell." (a [V] library limit). [P]
- For one's own sent messages: the same indicator (encrypting to self makes
  it possible).

### 7.3 In the list [P]

- Gmail shows nothing in the list [A]. Minimal proposal: a small grey
  `lock.fill` next to the date for conversations with at least one encrypted
  PGP/MIME message, decided **from structure only** (MIME type
  `multipart/encrypted` or armor in the body, i.e. `PGPDisplay.isCandidate`),
  without decrypting and without a signature verdict.
- Signed messages (DEC-108): a small grey `checkmark.seal.fill` in the same
  place, with no text (tooltip and VoiceOver: "Latest message body signed
  by <address>"), only when the newest message
  of the conversation has a **verified reading** equal to the reading pane's
  green "Body signed by …" (good signature over the whole body, bound to the
  sender shown). Never from the MIME structure, which anyone can forge. The
  readings are those already in memory (`PGPCenter.listSeals`, from messages
  opened): nothing is verified for the list, so the seal appears after the
  first open and clears with the readings (lock, sleep, keys, account).
  Encrypted and signed: the padlock only.
- The snippet of an encrypted message: Gmail shows the armor; replace it
  with "Encrypted message" in grey italics.

## 8. Security risks

| Risk | State today | What is needed |
|---|---|---|
| **EFAIL** (direct exfiltration through HTML, CBC/CFB gadgets) | [V] Handled in reading: integrity required (MDC/AEAD), only the decrypted entity rendered (never joined with the rest of the message), remote content blocked, encrypted parts inside mixed messages only on request and as text | Outbound: SEIPD v2 AEAD only [V]. In replies: never quote decrypted HTML |
| **Remote content in decrypted mail** | [V] `blocksRemoteContent` for the whole message | Decrypted HTML is shown (as Gmail does, owner's request, 01/12/2026) with the blocked CSP (`img-src data: cid:`, no other source), no scripts, no "Load images", and replies quote only its text part |
| **Trust model** | [V] Manual fingerprint confirmation; no web of trust; mark only if `From` matches a user ID | Outbound: encrypt only to confirmed keys; never bind a key to an address automatically (also for Autocrypt and WKD, scope D) |
| **Downgrade to cleartext** | — | Forbidden by the library [V]; in the client: no "send unencrypted" as a recovery action, and a test that proves it |
| **Bcc disclosure** | — | Separate copy or refusal (5.2) |
| **Subject in cleartext** | — | Warning in compose (5.4) |
| **Drafts and queues** | [V] Drafts on Gmail, queue in `scheduledSend` in cleartext inside the encrypted DB | Local drafts; encrypted raw in the queue (6.5) |
| **Logging** | [V] The library does not log; rPGP logs only if a `log` logger is installed | The client must never install one; no `print`/`os_log` of bodies, keys, passphrases; a test that looks for `Logger`/`print` in `PGP/` |
| **Passphrase in memory** | [V] Zeroed "best effort"; `String` copies unreachable | `SecureField` + immediate conversion to `Data`; 5-minute cache for signing |
| **Key loss** | — | Mandatory backup at generation |
| **Signing text other than what is shown** | — | Sign the exact MIME entity that is sent; no change (signature, footer, tracking) after signing |
| **Interoperability** | [V] Tested only with OpenPGP.js 6.3.3, and GnuPG inbound | Manual qualification with Thunderbird, Proton, GnuPG before claiming support |
| **Side channels** | [V] Two accepted advisories (DEC-051) | Unchanged |

## 9. Plan in small PRs

Tiers as in `CLAUDE.md`. All behind the `DREAMAIL_PGP` switch, which is
removed only afterwards (see below).

| # | PR (branch) | Content | Tier | Tests |
|---|---|---|---|---|
| 0 | library: `release v0.3.0` | Library release (Release workflow, dispatched by the orchestrator, DEC-059). First: settle the `0x00` defect on generation and close the audit's final verification | — (other repository) | Library CI; repeated generation run (≥ 2,000 keys) |
| 1 | `deps/dreamail-openpgp-v0.3.0` | Pin only, with the "Integrate dreamail-openpgp" workflow | Standard (dependency) | Full CI; `RPGPLinkedTests` unchanged |
| 2 | `feature/openpgp-engine-outbound` | `OpenPGPEngine`: `capabilities`, `generateKey`, `signDetached`, `planEncryption`, `encrypt`, `signEncrypt`; typed errors; calls on a dedicated thread | Standard | Fake engine; `RPGPLinkedTests` with generated keys: sign→verify, encrypt→decrypt, encrypt to self, error mapping |
| 3 | `feature/openpgp-key-generation` | Settings: generate, mandatory backup, Keychain, identity per address (migration) | Standard (storage, keys) | Keychain→row order and rollback; cancelled backup = no key; account removal (DEC-019); migration |
| 4 | `feature/openpgp-outbound-usability` | Notice "this key can't sign/encrypt" at import and in the list | Low risk | `inspect_keys` tests with RSA and legacy EdDSA keys (generated at run time with gpg, or public fixtures) |
| 5 | `feature/openpgp-mime-builder` | `MIMEBuilder` split: inner entity + `multipart/signed` / `multipart/encrypted` envelope (RFC 3156) | Standard | Exact bytes, CRLF, no 8bit in the signed part; own messages read back with `PGPInspection` |
| 6 | `feature/openpgp-compose-sign` | "Sign" button, passphrase, signing before "Undo send", signed raw in the queue (`rawMessage` migration) | Standard | Sign → verify in `PGPInspection`; undo; scheduled send without passphrase; error = no send |
| 7 | `feature/openpgp-compose-encrypt` | "Encrypt" button, padlock and popover, per-recipient plan, Bcc refused, no downgrade | Standard | Recipient without key blocks "Send"; Bcc; no path sends in cleartext; subject warning text |
| 8 | `feature/openpgp-local-drafts` | Local-only drafts with "Encrypt", deletion of the server draft | Standard (storage, deletion) | No `drafts.create/update` call with "Encrypt"; server draft deleted; account removed = drafts gone |
| 9 | `feature/openpgp-reply-forward` | Quote from the decrypted text, "Encrypt" inherited, AI off | Standard | Quote stays out of FTS and AI; confirmation to turn "Encrypt" off |
| 10 | `ux/openpgp-list-and-details` | Padlock in the list, "Encrypted message" snippet, "Import key…" and notes in the popover | Low risk | Padlock from structure only; the seal of signed mail only from verified readings (DEC-108) |
| 11 | `feature/openpgp-attachments-in-encrypted` | Listing and saving attachments inside an encrypted message | Standard | No disk write without an action; no automatic preview |

Then, separately: a per-account preference in place of the build switch
(after the manual test on the owner's Mac), interoperability qualification
with other clients, scope D (WKD, Autocrypt, protected headers, certificate
merging).

## 10. Decisions to ask the owner

1. Start scope C (DEC-045 leaves it for later).
2. Block sending when a recipient has no key, instead of falling back to
   cleartext as Gmail S/MIME does (5.2).
3. Encrypted drafts local only (6.5, option 1).
4. Bcc with "Encrypt": refused first, separate copies later (5.2).
5. 5-minute passphrase cache for signing (4.5).
6. Library work: the `0x00` defect, Argon2id re-protection of imported keys,
   certificate merging; and the public report to rPGP.
