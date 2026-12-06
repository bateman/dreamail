# feature/chat-upload

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-upload` | — | Unito (livello standard: rete, invio di file dell'utente): invio di file e immagini dal pannello Google Chat (DEC-151). Pulsante "+" nel campo di scrittura con "Upload from computer" (selettore di sistema, più file), file trascinati dal Finder e ⌘V di un'immagine o di file copiati; sopra il campo un chip per file con miniatura (immagini) o icona, nome, dimensione, avanzamento o errore e ×, che annulla il caricamento in corso. All'invio ogni file va a `media.upload` (`POST https://chat.googleapis.com/upload/v1/{space}/attachments:upload?uploadType=multipart`, scope `chat.messages.create` già concesso), al massimo 3 insieme, poi `spaces.messages.create` con testo (facoltativo) e `attachment[]` e lo stesso `requestId` anche in Retry; un file caricato non si ricarica. Oltre 200 MB il file è rifiutato prima della lettura; un errore resta sul suo chip e testo e chip restano nel campo, senza nulla pubblicato. Il messaggio inviato mostra subito le sue immagini (miniature locali) e i file con la visualizzazione di C1. La demo tiene i file caricati in memoria. Test unitari `ChatUploadTests`, test UI `testAttachPasteAndSendAnImage`. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-226** Invio di file in Google Chat (branch `feature/chat-upload`, DEC-151): in un DM, "+" → "Upload from computer" apre il selettore; scegli una foto e un PDF: compaiono due chip (miniatura per la foto, icona per il PDF) con nome e dimensione; scrivi un testo e premi Invio: i chip mostrano l'avanzamento, poi il messaggio compare con la foto e la scheda del PDF, e in Google Chat web l'altra persona vede testo, foto e PDF in un solo messaggio; ⌘V di uno screenshot copiato aggiunge un chip "image.png"; un file trascinato dal Finder aggiunge un chip; la × su un chip durante il caricamento lo toglie e il messaggio parte senza quel file; un file di oltre 200 MB mostra "Larger than 200 MB" e la freccia resta spenta finché non lo togli; un `.exe` rifiutato da Google mostra l'errore sul chip e il testo resta nel campo; senza rete l'invio fallisce sul chip, e con la rete di nuovo Invio lo manda una volta sola. |

## CHANGELOG.md: Unreleased

- **Send files and images in Google Chat.** The "+" button in the Chat
  compose box uploads files from the Mac; you can also drag files onto it
  or paste an image. Each file shows as a chip with its name, size and
  upload progress, and can be removed before sending. Files up to 200 MB,
  as in Google Chat; if an upload fails, the error shows on its chip and
  your text stays.

## docs/registro-decisioni.md: Decisioni

| DEC-151 | **Google Chat: invio di file e immagini come Google Chat web** (applica DEC-141 e DEC-144) | Come Google Chat web: "+" → "Upload from computer" (più file), trascinamento dal Finder e ⌘V di un'immagine (se gli appunti hanno anche testo, si incolla il testo) o di file; un chip per file sopra il campo, testo facoltativo. Nessuno scope nuovo: `media.upload` chiede `chat.messages.create` (DEC-141). Caricamento `multipart/related` (metadati JSON con il solo nome del file, mai il percorso, poi i byte) a `https://chat.googleapis.com/upload/v1/{space}/attachments:upload`, nello stesso spazio del messaggio; il token va solo a `chat.googleapis.com` in https e un reindirizzamento altrove non si segue (regola di `ChatRedirectGuard`). Il tipo MIME va in un'intestazione: solo `tipo/sottotipo`, altrimenti `application/octet-stream`. Oltre 200 MB (il limite di Google) il file è rifiutato prima di copiarlo; al momento della scelta se ne fa una copia privata (un clone su APFS; un file trascinato perde l'accesso) nella cartella temporanea dell'app, `ChatUploads/<uuid>/<nome>`, solo per il proprietario, che se ne va con il chip (rimozione, invio riuscito, account dimenticato o rifiutato da Google) e all'avvio; se Google rifiuta l'account restano il testo scritto, i messaggi non inviati e i chip senza file (da riallegare dopo il ricollegamento), e un messaggio non inviato i cui file sono stati tolti non parte senza di essi; durante il caricamento il file è mappato e il corpo multipart sta in memoria (al massimo 200 MB per file, 3 caricamenti insieme); 20 file per messaggio. Nessun avviso locale per i tipi a rischio: Google Chat web non ne mostra e Google rifiuta da sé i tipi bloccati; l'errore (400/415 "Google Chat doesn't accept this file", 413 troppo grande, 429 con il backoff dell'account) resta sul chip, testo e chip restano e nulla è pubblicato; un nuovo invio ricarica solo i file non caricati. Il messaggio si crea dopo tutti i caricamenti, con `requestId` uguale al `messageId` anche in Retry (DEC-141), senza ricaricare i file. Il messaggio inviato mostra subito immagini (miniature locali) e file con la visualizzazione di DEC-144. Nomi e contenuti dei file non vanno nei log, all'AI, a MCP o alla ricerca (DEC-121). Fuori ambito perché l'API non li offre: messaggi vocali, GIF e sticker. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.92** | Aggiunta DEC-151 (Google Chat: invio di file e immagini). |
