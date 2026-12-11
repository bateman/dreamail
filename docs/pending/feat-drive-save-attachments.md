# feat/drive-save-attachments

## docs/piano-sviluppo.md: Stato

| — | `feat/drive-save-attachments` | — | Unito (livello standard): "Add to Drive" per gli allegati ricevuti e il foglio "Move" di Organize, come Gmail web; permesso Drive separato (DEC-209). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-336** Permesso Drive (branch `feat/drive-save-attachments`, DEC-209): su un account senza permesso Drive, passa su un allegato e clicca l'icona Drive: compare "Allow Google Drive access?"; "Continue in Browser" apre il consenso di Google con il solo scope Drive; dopo il consenso il file viene salvato in My Drive.
- ☐ **C-337** "Add to Drive" nell'intestazione degli allegati (branch `feat/drive-save-attachments`): con più allegati li salva tutti in My Drive; l'intestazione diventa "✓ Added to Drive" grigio e sotto compare "Added to My Drive  Organize  ×". I file sono in drive.google.com con nome e contenuto giusti (anche un allegato oltre 5 MB).
- ☐ **C-338** Icona Drive di un allegato (branch `feat/drive-save-attachments`): salva solo quel file; l'icona diventa una cartella e ricliccandola si apre il foglio "Move “<nome>”".
- ☐ **C-339** Organize (branch `feat/drive-save-attachments`): il foglio mostra "Current location: My Drive" (l'icona accanto apre la cartella in Drive nel browser), le schede Suggested / Starred / All locations e la ricerca; in All locations si entra nelle sottocartelle e si torna indietro; Move resta disattivato finché non si sceglie una cartella e il piè mostra il percorso; dopo Move il file è nella cartella scelta. Le cartelle colorate in Drive mantengono il colore.
- ☐ **C-340** Errori Drive (branch `feat/drive-save-attachments`): con la Google Drive API disattivata nel progetto Cloud, "Add to Drive" dice "Google Drive API is not enabled…"; dopo aver revocato l'accesso dall'account Google, l'azione successiva chiede di nuovo il permesso.

## CHANGELOG.md: Unreleased

- **Add attachments to Google Drive, as in Gmail.** A message's attachments
  header has "Add to Drive", and each attachment's hover buttons a Drive
  button: the files go to My Drive, then "Organize" moves them to a folder
  (Suggested, Starred, All locations, or search). The first time, DreaMail
  asks for Google Drive access for that account in your browser; in your
  Google Cloud project, enable the Google Drive API and add the `drive`
  scope (see the README).

## docs/registro-decisioni.md: Decisioni

| DEC-209 | **Google Drive: "Add to Drive" e Organize come Gmail, scope `drive` con consenso separato** | Come Gmail web: nell'intestazione degli allegati "Add to Drive" li salva tutti in My Drive; l'hover di ogni allegato ha un pulsante Drive accanto a download. Dopo il salvataggio l'intestazione diventa "✓ Added to Drive" (disattivato), il pulsante del file diventa una cartella che apre il foglio "Move" e compare il popover "Added to My Drive · Organize · ×". Il foglio "Move" ha la posizione attuale (con link alla cartella in Drive), le schede Suggested (cartelle usate di recente), Starred e All locations (navigazione da My Drive), la ricerca per nome, e Move attivo solo con una cartella scelta (il piè mostra il percorso). Scope `https://www.googleapis.com/auth/drive` (riservato, come `chat.messages`): `drive.file` vede solo i file creati dall'app, quindi non elenca le cartelle dell'utente né (in compose) inserisce o condivide file esistenti. Consenso separato con token proprio (`driveRefreshToken.<account>`), chiesto alla prima azione Drive dell'account con una spiegazione (le app desktop non estendono un consenso); un token revocato o uno scope mancante fanno chiedere di nuovo, mai un errore muto. Drive API v3 via URLSession, nessuna dipendenza nuova: multipart fino a 5 MB, oltre sessione resumable (un solo PUT, solo verso `www.googleapis.com/upload/drive/`); ogni stringa nelle query Drive è tra apici con `\` e `'` escapati; il tipo MIME scelto dal mittente passa solo se è un `type/subtype` sicuro e non un tipo Google. Lo stato "Added to Drive" resta in memoria per la sessione. Niente "Shared drives" in All locations. Nella demo un Drive finto in memoria (`DriveDemo`). | Più vicino a Gmail e più utile di `drive.file`; con il proprio progetto OAuth lo scope riservato non richiede la verifica di Google. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.30** | Aggiunta DEC-209: Google Drive, "Add to Drive" e Organize come Gmail, scope `drive` con consenso separato. |
