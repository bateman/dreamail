# fix/superseded-calendar-invites

## docs/piano-sviluppo.md: Stato

| — | `fix/superseded-calendar-invites` | — | Unito (livello standard): inviti superati nella conversazione (DEC-156, idea da Postie `Calendar/CalendarConversationModel.swift`, commit bb09ec2). La conversazione legge le parti calendario dei messaggi ricevuti (al massimo i 20 più recenti che ne hanno, dal più recente; una lettura per parte per sessione, condivisa con la scheda, solo in memoria e limitata) e dice a ogni scheda se un messaggio successivo inviato dall'organizzatore stesso, con lo stesso UID (e RECURRENCE-ID), l'ha aggiornata o annullata: la scheda vecchia mostra Accept, Decline e Maybe disattivati con "This invitation has been updated" o "This event has been cancelled". Contano solo REQUEST e CANCEL; la propria risposta (REPLY), COUNTER e PUBLISH no. Un invito più recente illeggibile lascia attiva la scheda vecchia. Un VEVENT con UID, DTSTART, DTEND, SEQUENCE, ORGANIZER o RECURRENCE-ID ripetuti non si può più accettare (ambiguo). La parte calendario di un messaggio inoltrato come allegato (`message/rfc822`) non è più presa per quella del messaggio esterno: prima la rilettura di un invito inline poteva restituire quella del messaggio allegato; le righe già salvate per un invito così non mostrano più alcuna scheda. Demo: t15 con un invito e il suo aggiornamento. Test unitari e UI. Prove manuali: C-231, C-232. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-231** Inviti superati (branch `fix/superseded-calendar-invites`, DEC-156): da un altro account creare un evento in Google Calendar e invitare l'account di prova; in DreaMail la scheda dell'invito offre Accept, Decline, Maybe. Rispondere Accept: la scheda resta attiva (la propria risposta non disattiva nulla). Cambiare l'orario dell'evento: nella stessa conversazione la scheda vecchia mostra i pulsanti disattivati e "This invitation has been updated", la nuova si può accettare e la risposta arriva all'organizzatore con l'orario nuovo. Annullare l'evento: le schede precedenti dicono "This event has been cancelled" e non si possono usare. Confrontare ogni passo con la stessa conversazione in Gmail web.
- ☐ **C-232** Testi delle schede superate (branch `fix/superseded-calendar-invites`, DEC-156): durante C-231 annotare cosa scrive Gmail web su un invito aggiornato e su uno annullato, e confrontarlo con "This invitation has been updated" e "This event has been cancelled" di DreaMail; se Gmail usa altre parole, aprire una correzione con quelle.

## CHANGELOG.md: Unreleased

- **Old invitations in a conversation can no longer be answered.** When the
  organizer moves or cancels an event in a later message, the earlier
  invitation card disables Accept, Decline and Maybe and says "This
  invitation has been updated" or "This event has been cancelled"; the
  latest one stays answerable. Your own reply disables nothing. An
  invitation that names its UID, start, sequence or organizer twice can't
  be answered, and an invitation inside a forwarded message is no longer
  read as the outer message's own.

## docs/registro-decisioni.md: Decisioni

| DEC-156 | **Inviti superati nella conversazione** | Un invito (METHOD:REQUEST) è superato quando nella stessa conversazione un altro messaggio porta un METHOD:REQUEST o METHOD:CANCEL dello stesso ORGANIZER (confronto senza maiuscole), con lo stesso UID e lo stesso RECURRENCE-ID. Conta solo un messaggio il cui mittente (From) è l'ORGANIZER dell'ICS: un annullamento finto inserito nella conversazione da altri non disattiva nulla. Non contano i messaggi inviati dall'utente (un proprio inoltro dell'invito), le bozze e i messaggi nel Cestino. Un CANCEL (o STATUS:CANCELLED) della serie intera, senza RECURRENCE-ID, supera le occorrenze che lo precedono nella conversazione, qualunque SEQUENCE abbiano. REPLY, COUNTER, DECLINECOUNTER e PUBLISH non contano mai: la propria risposta non disattiva la scheda. Vince il messaggio con SEQUENCE maggiore, o uguale e successivo (per data interna, a parità per posizione nella conversazione); una SEQUENCE minore arrivata dopo non supera nulla. La scheda superata disattiva Accept, Decline e Maybe e dice "This invitation has been updated" o, se il più recente è un annullamento, "This event has been cancelled" (testi scelti qui: quelli di Gmail web non sono verificati, C-232). Un invito più recente che non si riesce a leggere (rete, troppo grande, ICS non valido) non supera nulla: la scheda vecchia resta attiva, perché disattivarla per un messaggio illeggibile toglierebbe la risposta senza motivo verificabile (Postie fa il contrario). Nemmeno un VEVENT ambiguo supera nulla. Si leggono le parti calendario dei 20 messaggi più recenti che ne hanno, dal più recente, e la lettura si ferma quando la conversazione si chiude; ogni parte una volta per sessione, in una cache in memoria di 200 parti (per account, messaggio e allegato) condivisa con la scheda e svuotata alla rimozione dell'account. Un errore di rete non resta in cache. Il confronto di RECURRENCE-ID è sul testo della riga ricostruita: lo stesso istante scritto in un altro fuso non coincide. Un VEVENT con UID, DTSTART, DTEND, SEQUENCE, ORGANIZER o RECURRENCE-ID ripetuti è ambiguo e non si può accettare (regola di Postie, `ICalendarParser.swift`). La parte calendario inline di un messaggio allegato (`message/rfc822`) non è del messaggio esterno: né scheda né rilettura; una riga salvata prima per un invito così non mostra alcuna scheda, e l'esito resta in cache. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.97** | Aggiunta DEC-156 (inviti superati nella conversazione). |
