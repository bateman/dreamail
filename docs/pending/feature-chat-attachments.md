# feature/chat-attachments

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-attachments` | — | Unito (livello standard: rete, archiviazione, download autenticato): immagini e file nel pannello Google Chat (PR C1 del piano `docs/plans/2026-12-05-parked-work-analysis.md`, DEC-144). Decodifica completa di `attachment[]` (`contentName`, `contentType`, `source`, `attachmentDataRef.resourceName`, `driveDataRef.driveFileId`) e di `attachedGifs`; in cache come JSON nella colonna `attachments` dei messaggi (migrazione v92). Le immagini caricate si scaricano con `media.download` (token solo verso `chat.googleapis.com`, `Range` a 25 MB, tipo controllato da ImageIO), si riducono a 640 px e restano nel database cifrato (tabella `googleChatImage`, 100 MB, a cascata con il messaggio): griglia di miniature, un clic apre Quick Look. Gli altri file sono una scheda con icona, nome e tipo; un clic li scarica nella cache degli allegati (al massimo 200 MB) e li apre. I file Drive sono una scheda che apre Drive nel browser, senza permesso Drive. Le GIF vengono dal loro host con le regole delle immagini remote. Al massimo 3 download insieme, solo per le righe visibili; un 429 usa il backoff esistente. Tutto se ne va con il messaggio, con la disconnessione, con la rimozione dell'account e con il Chat spento. Demo: una conversazione con due immagini, un PDF e un file Drive serviti dal trasporto finto. Test unitari su decodifica, richiesta di download, limiti, cache e pulizie; test UI con il Chat attivo. Prove manuali: C-218. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-218** Immagini e file in Google Chat (branch `feature/chat-attachments`, DEC-144): in un DM con un messaggio con due foto inviate da Google Chat web, il pannello mostra due miniature affiancate; un clic apre la foto intera in Quick Look ed Esc la chiude; un PDF caricato compare come scheda con nome e tipo e un clic lo apre in Anteprima; un file Drive condiviso compare come scheda e un clic apre Drive nel browser; una GIF dal selettore di Google Chat si vede; dopo il riavvio senza rete le miniature ci sono ancora; disconnettendo Chat in Impostazioni → Account la cartella `chat` dell'account in `DreaMailAttachments` (cartella temporanea) sparisce.

## CHANGELOG.md: Unreleased

- **Images and files in Google Chat.** Photos sent in a conversation show
  as thumbnails; click one to see it full size in Quick Look. Other files
  show as a card with their icon, name and type: click to download and
  open them. Google Drive files open in the browser, and GIFs show too.
  Thumbnails are kept in the encrypted cache and go with the message, the
  Chat connection or the account.

## docs/registro-decisioni.md: Decisioni

| DEC-144 | **Google Chat: immagini e file dall'API di Google** (modifica DEC-121) | Il proprietario ha modificato DEC-121 il 5 dicembre 2026 (DEC-134): la Chat può mostrare immagini e file dall'API di Google, le foto dei mittenti e le anteprime dei link web scaricate dal Mac; resta che il contenuto di Chat non va mai nei log, all'AI, a MCP o alla ricerca. PR C1: le immagini caricate (`image/*` tranne SVG, `UPLOADED_CONTENT`) si scaricano con `media.download` (`GET https://chat.googleapis.com/v1/media/{resourceName}?alt=media`, permesso `chat.messages.readonly` già concesso), mai da `thumbnailUri` o `downloadUri`, che Google riserva alle persone; il token va solo a `chat.googleapis.com` in https; `Range` chiede al massimo 25 MB per una miniatura e 200 MB per un file aperto (il limite di Google Chat); a ImageIO arrivano solo JPEG, PNG, GIF, WebP (firma dei primi byte, come per le immagini remote) e HEIC/HEIF (marca `ftyp`), il tipo letto da ImageIO deve coincidere, al massimo 25 milioni di pixel, poi l'immagine è ricodificata a 640 px (JPEG, PNG con trasparenza); un'immagine in altro formato resta un riquadro vuoto che si apre comunque in Quick Look. Un file dichiarato immagine ma con un nome a rischio (app, script, installer) diventa una scheda file, con l'avviso. Le miniature stanno nel database cifrato (tabella `googleChatImage`, a cascata con il messaggio, 100 MB, le più vecchie escono prima); i file aperti e le immagini intere per Quick Look stanno nella cache degli allegati, cartella `chat` dell'account, solo per il proprietario e in quarantena, e se ne vanno alla disconnessione, al rifiuto di Google (DEC-119), alla rimozione dell'account e al successivo avvio; la copia di un file aperto da un messaggio poi cancellato o uscito dalla cache resta fino a uno di questi momenti (è aperta, magari, in un'altra app). I file Drive (`DRIVE_FILE`) aprono `drive.google.com/open?id=` nel browser, con l'id controllato: nessun permesso Drive. Le GIF (`attachedGifs`) vengono dal loro host con le regole delle immagini remote (https, host pubblico, 2 MB). Come Google Chat web: un'immagine sola grande, più immagini in griglia; un file come scheda con icona, nome e tipo; per i file a rischio lo stesso avviso della posta. Al massimo 3 download insieme e solo per le righe visibili; 429 sospende l'account con il backoff esistente. |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.84** | Aggiunta DEC-144 (Google Chat: immagini e file dall'API di Google). |
