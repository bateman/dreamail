# feature/contact-photos

## docs/piano-sviluppo.md: Stato

| — | `feature/contact-photos` | — | Unito (livello standard: rete, archiviazione, migrazione v99): foto Google dei contatti dove Gmail web mostra un volto (DEC-161). Il pannello Contatti, l'avatar del mittente di ogni messaggio nella conversazione e Chat (righe dei DM, gruppi di messaggi, elenco delle menzioni, quando manca l'`avatarUrl` di Chat) mostrano la foto del contatto Google; altrimenti le iniziali. La foto si scarica solo per le persone mostrate (al massimo 4 alla volta, coda di 100), con `AccountPhotoFetcher` (host Google in allowlist, nessun token, nessun cookie, limiti di dimensione), ridotta a 64 px e salvata nel database cifrato (`contactPhoto`, v99, al massimo 1000), aggiornata ogni 24 ore; va via con il contatto, con la disconnessione dei Contatti e con la rimozione dell'account. Nella conversazione nessuna foto se il mittente non supera DMARC. Chat non dà l'indirizzo delle persone: l'abbinamento usa l'id del profilo Google del contatto (`metadata.sources` di tipo `PROFILE`, nuova colonna `contact.profileId`) uguale a `users/{id}`. Esclusi i chip e i suggerimenti dei destinatari in composizione. Demo: Sam Saved, Sam Taylor, Dee Example e Olive Other con foto disegnate. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-238** Foto dei contatti (branch `feature/contact-photos`, DEC-161), con l'account reale e i Contatti Google connessi: nel pannello Contatti i contatti con una foto Google la mostrano, gli altri le iniziali; aprendo una conversazione di un contatto con foto, la foto compare accanto ai suoi messaggi, e le iniziali per chi non ne ha; in Chat il DM con due persone mostra le loro foto se sono tra i contatti con un profilo Google (salvati o "Altri contatti"), altrimenti le iniziali. Annotare chi resta con le iniziali pur avendo una foto in Gmail web.

## CHANGELOG.md: Unreleased

- **Contacts' faces.** With Google Contacts connected, a contact's Google
  photo now shows in the Contacts panel, beside each of their messages in a
  conversation, and in Chat when Chat itself gives no photo; initials stay
  for everyone else. Photos are fetched only for people on screen, a few at
  a time, from Google's photo hosts without a token or cookies, kept small in
  the encrypted database, refreshed daily and deleted with the contacts.

## docs/registro-decisioni.md: Decisioni

| DEC-161 | **Foto dei contatti Google nel pannello, nella conversazione e in Chat** (estende DEC-026, modifica DEC-146) | Come Gmail web: la foto del contatto compare nel pannello Contatti, come avatar del mittente di ogni messaggio della conversazione (l'elenco delle conversazioni resta senza avatar, come Gmail web per impostazione predefinita) e in Chat come ripiego quando l'`avatarUrl` di Chat manca. Fonte: l'URL della prima foto non predefinita che la People API dà per ogni contatto salvato o "Altro contatto" (DEC-145); nessuna richiesta in più alla People API. Abbinamento: per indirizzo in minuscolo, per ognuno degli indirizzi del contatto, con gli indirizzi Gmail senza punti e senza `+etichetta` e `googlemail.com` come `gmail.com`; a parità vince il contatto salvato. Chat non dà l'indirizzo delle persone con l'autenticazione utente: l'abbinamento usa l'id del profilo Google del contatto (`metadata.sources` di tipo `PROFILE`), che è l'id di `users/{id}`; un contatto senza profilo Google non dà foto in Chat. DEC-146 cambia: il ripiego non è più la People API in tempo reale ma la cache dei contatti. Nella conversazione la foto non compare se il mittente non supera DMARC (`senderAuth` falso): un mittente falsificato non prende il volto di un contatto; la foto propria resta quella dell'account (DEC-026). Scaricamento pigro: solo per le persone mostrate, al massimo 4 alla volta, coda di 100 (le richieste più vecchie cadono), con `AccountPhotoFetcher` (solo https verso `lh3`–`lh6.googleusercontent.com`, nessun token, nessun cookie, nessun redirect, 1 MB, 64 px PNG). Archiviazione nel database cifrato (`contactPhoto`, v99) a cascata con il contatto, al massimo 1000 foto (restano le più recenti); aggiornamento dopo 24 ore, un'ora dopo un errore senza foto salvata; un errore conserva la foto salvata. Si cancellano con la disconnessione dei Contatti, con la sincronizzazione completa e con la rimozione dell'account. Privacy: le richieste vanno solo agli host Google, che conoscono già questi contatti; nulla nei log, in Ask AI o in MCP. Esclusi per ora i chip e i suggerimenti dei destinatari in composizione. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **1.04** | Aggiunta DEC-161 (foto dei contatti Google nel pannello Contatti, nella conversazione e in Chat; estende DEC-026 e modifica DEC-146). |
