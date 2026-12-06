# feature/chat-sender-photos

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-sender-photos` | — | Unito (livello standard: rete, archiviazione): foto dei mittenti nel pannello Google Chat (PR C4 del piano `docs/plans/2026-12-05-parked-work-analysis.md`, DEC-146). `avatarUrl` decodificato dal `sender` dei messaggi e dalle membership; solo gli URL degli host di Google già ammessi per la foto dell'account (`lh3`–`lh6.googleusercontent.com`, https) finiscono nella tabella `googleChatAvatar` (migrazione v93, chiave account e utente, a cascata con la connessione Chat). Il download passa per `AccountPhotoFetcher`: nessun token, nessun cookie, nessun redirect, 1 MB al massimo, ricodifica PNG a 64 px; al massimo 10 foto per giro di polling, la prima che fallisce chiude il giro; aggiornamento ogni 24 ore (un'ora dopo un errore senza foto). Foto rotonda da 32 pt accanto al primo messaggio di ogni gruppo e nelle righe dei DM; altrimenti le iniziali. Se ne vanno con le persone non più in cache (pulizia oraria), con la disconnessione, con il rifiuto di Google, con la rimozione dell'account e con il Chat spento. Demo: foto disegnate in locale per Ada, Cy, Eli, Gus e l'utente; Bo, Dee e Fay con le iniziali. Test unitari su decodifica, host ammessi, archiviazione, intervallo e pulizie; test UI con il Chat attivo. Prove manuali: C-219. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-219** Foto dei mittenti in Google Chat (branch `feature/chat-sender-photos`, DEC-146): in un DM con una persona che ha una foto Google, la riga della lista e il primo messaggio di ogni gruppo mostrano la foto rotonda, i messaggi successivi dello stesso gruppo no; in uno spazio con nome i mittenti con foto la mostrano e quelli senza (o con la lettera generata da Google) mostrano l'iniziale o la lettera di Google; dopo il riavvio senza rete le foto ci sono ancora; disconnettendo Chat le foto spariscono; quanti mittenti restano senza foto (per decidere il ripiego sulla People API).

## CHANGELOG.md: Unreleased

- **Sender photos in Google Chat.** Each group of messages starts with the
  sender's round Google photo, and direct messages show it in the list.
  People without a photo keep their initial. Photos are fetched without
  your sign-in, kept in the encrypted cache, refreshed daily, and go with
  the Chat connection or the account.

## docs/registro-decisioni.md: Decisioni

| DEC-146 | **Google Chat: foto dei mittenti** (applica DEC-144) | Fonte: `avatarUrl` della risorsa User, che con l'autenticazione utente Google compila solo nel `sender` dei messaggi, nelle annotazioni e nelle membership, e solo per chi condivide uno spazio o ha affinità con l'utente; nessun ripiego sulla People API finché le prove C-219 non mostrano molti mittenti senza foto. Si usano il `sender` e le membership (non le annotazioni). Sicurezza come la foto dell'account: solo https verso `lh3`–`lh6.googleusercontent.com` scritti per esteso, nessun token, nessun cookie, nessun redirect, 1 MB, una sola immagine JPEG/PNG/WebP fino a 4096 px, ricodificata PNG a 64 px (32 pt) senza profilo né metadati. Archiviazione: tabella `googleChatAvatar` nel database cifrato, chiave account e `users/{id}`, con l'ultimo URL ammesso; a cascata con la connessione Chat (disconnessione, rimozione dell'account, Chat spento all'avvio), cancellata al rifiuto di Google, e la pulizia oraria toglie chi nessun membro o messaggio in cache nomina più. L'URL non sta sulla riga del membro: negli spazi con nome i membri non si leggono, i mittenti sì. Aggiornamento: un URL nuovo si scarica al successivo aggiornamento, non subito (Google può cambiarne la grafia a ogni lettura); ogni 24 ore, un'ora dopo un errore senza foto, al massimo 10 per giro, uno alla volta, e il primo errore chiude il giro. Come Google Chat web: la foto rotonda a sinistra del primo messaggio di un gruppo (stesso mittente entro 5 minuti), allineata al nome; i messaggi seguenti tengono la colonna vuota; per i propri messaggi la propria foto (in mancanza, quella dell'account). La lettera generata da Google per chi non ha foto non si distingue dall'URL e si mostra com'è, come fa Google Chat; la vecchia sagoma predefinita diventa l'iniziale. La foto è letta da VoiceOver come "Photo of <nome>". |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.85** | Aggiunta DEC-146 (Google Chat: foto dei mittenti). |
