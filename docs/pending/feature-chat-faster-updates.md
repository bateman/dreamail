# feature/chat-faster-updates

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-faster-updates` | — | Unito (livello standard): aggiornamenti più rapidi della conversazione aperta nel pannello Chat (DEC-152). Con il pannello visibile e l'app in primo piano la conversazione aperta si rilegge ogni 3 s invece di 10 s (10 s in Low Power), con una sola chiamata `spaces.messages.list` (ultimi 50: messaggi nuovi, modifiche, reaction, cancellazioni) invece di due: lo stato di lettura della conversazione aperta non si rilegge più a ogni giro (la segna letta il pannello, la rilegge il polling dell'elenco). Prima: 12 chiamate al minuto (6 `spaceReadState` + 6 `messages.list`); dopo: 20 `messages.list` al minuto; l'elenco resta a 30 s. Pannello nascosto, app in background o Mac in stop: nessun giro rapido, come prima. Backoff per account invariato (429, 5xx). Un giro che non cambia nulla non ridisegna il pannello. Nessuno scope nuovo, nulla di nuovo in cache, nei log, all'AI, a MCP o alla ricerca. La demo con `-chatDemoIncoming YES` simula un messaggio in arrivo per il test UI. Test unitari su cadenza, una chiamata per giro e unione per nome (modifiche, reaction, nessun doppione), backoff, conti delle quote, nessun ridisegno senza cambi; test UI `ChatIncomingUITests`. Prove manuali: C-227. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-227** Chat più rapida (branch `feature/chat-faster-updates`, DEC-152): con il pannello Chat aperto su una conversazione e DreaMail in primo piano, un messaggio mandato dal telefono da un'altra persona compare entro circa 3 s; una modifica e una reaction aggiunte dal telefono a un messaggio recente compaiono entro circa 3 s; il messaggio non compare due volte; un messaggio mandato da DreaMail compare una volta sola; con DreaMail in background o il pannello chiuso il messaggio arriva solo al giro dell'elenco (fino a circa 4 minuti in background); in Low Power la conversazione aperta si aggiorna entro circa 10 s; nessun avviso "Google Chat is busy" dopo 10 minuti con il pannello aperto.

## CHANGELOG.md: Unreleased

- **Faster Chat updates.** With the Chat panel on screen and DreaMail
  frontmost, new messages, edits and reactions in the open conversation
  appear within about 3 seconds (10 in Low Power Mode), up from 10. Each
  update is one request to Google Chat; nothing changes in the background.

## docs/registro-decisioni.md: Decisioni

| DEC-152 | **Google Chat: conversazione aperta ogni 3 s con `messages.list`, non `spaceEvents.list`** (modifica DEC-119) | Come Google Chat web, i messaggi nuovi, le modifiche e le reaction della conversazione aperta devono arrivare in pochi secondi, senza push (Pub/Sub non è praticabile per un'app desktop) e senza scope nuovi. Misura prima: con il pannello visibile e l'app attiva, conversazione aperta ogni 10 s con `spaceReadState` + `messages.list` (12 chiamate al minuto), elenco ogni 30 s (`spaces.list` più stato di lettura e messaggi degli spazi mossi o non letti). Scelta: la conversazione aperta si rilegge ogni 3 s con il solo `messages.list` degli ultimi 50 (20 chiamate al minuto), 10 s in Low Power, mai con pannello nascosto o app non attiva; lo stato di lettura della conversazione aperta lo rilegge il giro dell'elenco. Alternative scartate: `spaces.spaceEvents.list` darebbe solo i cambi dopo un istante, ma la pagina dei limiti di Google non lo cita (quota non nota), la documentazione non dice quale scope serve per ciascun tipo di evento né cosa risponde se ne manca uno, gli eventi di reaction non portano i conteggi (servirebbe rileggere il messaggio) e andrebbe scritto un secondo modo di aggiornare la cache; un `messages.list` con `filter=createTime > X` trova solo i messaggi nuovi (il filtro non accetta `lastUpdateTime`), quindi modifiche e reaction richiederebbero comunque la finestra intera, con più chiamate. Quote (developers.google.com/workspace/chat/limits): 3.000 letture di messaggi al minuto per progetto e 15 letture al secondo per spazio; un utente con il pannello aperto ne usa circa 23 al minuto (0,4 al secondo), e il progetto è quello dell'utente (client OAuth portato dall'utente, sezione 3). L'elenco resta a 30 s: ogni giro rilegge lo stato di lettura di tutti gli spazi non letti, quindi accelerarlo costerebbe in proporzione. Backoff per account invariato (429 e Retry-After, due 5xx di fila). Un giro senza cambi non ridisegna il pannello. Nulla di nuovo in cache, nei log, all'AI, a MCP o alla ricerca (DEC-121, DEC-144). |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.93** | Aggiunta DEC-152 (Google Chat: conversazione aperta ogni 3 s con `messages.list`). |
