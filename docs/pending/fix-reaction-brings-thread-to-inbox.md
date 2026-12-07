# fix/reaction-brings-thread-to-inbox

## docs/piano-sviluppo.md: Stato

| — | `fix/reaction-brings-thread-to-inbox` | — | Unito (livello standard): una reaction con emoji ricevuta conta come una risposta per il posto della conversazione, come Gmail web (DEC-165, rivede DEC-133). In `SyncEngine.deriveThread` i messaggi di reaction entrano in Posta in arrivo, stato non letto, data, ultimo messaggio in arrivo (ordine della Posta in arrivo, notifiche, risveglio dal posticipo), scheda e anteprima (lo snippet di Gmail della reaction); oggetto, partecipanti, numero di messaggi e allegati restano senza di loro, e la reaction resta un chip. Aprire la conversazione la segna letta per intero (modifica a livello di conversazione), reaction compresa; con la conversazione aperta, una reaction che arriva viene segnata letta come una risposta (`MarkReadOnOpen` segue la data della conversazione, non più il numero di messaggi). Le reaction dell'utente (solo SENT) non portano la conversazione in Posta in arrivo. Le conversazioni già in cache con una reaction vengono ricalcolate una volta all'avvio, prima della base delle notifiche (`meta.rederived.reactions.v1`), tranne quelle con una modifica in coda: nessuna migrazione. Demo: t16, messaggio inviato con la reaction di Riley. Test unitari (percorso di sincronizzazione su database nuovo) e UI. Prove manuali: C-244. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-244** Reaction come risposta (branch `fix/reaction-brings-thread-to-inbox`, DEC-165): l'account A scrive all'account B; B reagisce con un'emoji in Gmail. In DreaMail la conversazione di A torna in Posta in arrivo, non letta, in cima per la data della reaction, con l'anteprima della reaction; aperta, mostra un solo messaggio con il chip e diventa letta. Una reaction di A a un messaggio di B non porta la conversazione in Posta in arrivo di A.

## CHANGELOG.md: Unreleased

- **A reaction brings the conversation back, as in Gmail.** When someone
  reacts with an emoji to your message, the conversation comes back to the
  Inbox, unread, at the top by the reaction's date, with the reaction as
  its preview, and notifies like new mail. The reaction still shows as a
  chip under the message. Your own reactions do not move a conversation to
  the Inbox.

## docs/registro-decisioni.md: Decisioni

| DEC-165 | **Una reaction ricevuta conta come una risposta per il posto della conversazione** | Rivede la parte «elenco e notifiche» di DEC-133, su richiesta del proprietario e come Gmail web: il messaggio di reaction porta le sue etichette (INBOX, UNREAD, categoria) nella conversazione, che quindi torna in Posta in arrivo e non letta; la data, l'ultimo messaggio in arrivo (ordine, notifica come nuova posta con la regola esistente, risveglio dal posticipo, «ricorda se nessuna risposta») e l'anteprima (lo snippet di Gmail) sono quelli della reaction se è la più recente. Il mittente di una reaction conta come mittente della conversazione: se è bloccato, la conversazione va in Spam come per una sua risposta. Restano di DEC-133: la reaction è un chip, non un messaggio; non conta nel numero di messaggi, nei partecipanti né nell'oggetto. Le reaction dell'utente hanno solo SENT, quindi non portano la conversazione in Posta in arrivo, ma ne aggiornano data e anteprima come una risposta inviata. Conversazioni già in cache: ricalcolo una volta all'avvio, prima della base delle notifiche, senza notifiche per le reaction già presenti. |

## docs/registro-decisioni.md: Versioni

| 2026-12-07 | **1.09** | Aggiunta DEC-165: una reaction ricevuta riporta la conversazione in Posta in arrivo, non letta, con data e anteprima della reaction (rivede DEC-133). |
