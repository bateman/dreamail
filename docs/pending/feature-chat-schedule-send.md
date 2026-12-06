# feature/chat-schedule-send

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-schedule-send` | — | Unito (livello standard): invio programmato nel pannello Chat, come Google Chat web (DEC-153). Il menu accanto alla freccia di invio offre "Schedule send", con i preset e il campo in linguaggio naturale dell'invio programmato della posta; il messaggio aspetta in una riga "Scheduled" sopra il campo (testo, ora, Edit, Send now, Cancel) che dice "Sends from this Mac; DreaMail must be open". L'API Chat non programma: il messaggio resta sul Mac, nel database cifrato (tabella `googleChatScheduled`, migrazione v96, a cascata dalla conversazione: va via con la disconnessione, la rimozione dell'account, l'interruttore spento, l'uscita dalla conversazione, il rifiuto di Google e la purga dopo 7 giorni senza permessi), e DreaMail lo pubblica all'ora, solo con l'app aperta. Il `messageId` è fissato alla programmazione ed è anche il `requestId`: un nuovo tentativo non pubblica mai due volte. Oltre 10 minuti di ritardo (app chiusa, Mac in stop) non parte da solo: resta "Not sent at the scheduled time" con Retry, Edit e Cancel. Un errore all'ora resta "Not sent" con Retry. File esclusi. Nulla nei log, nell'indice di ricerca, in Ask AI o in MCP. Test unitari (ora, ritardo all'avvio, stesso id ai tentativi, Edit, Cancel, purge) e test UI nella demo. Prove manuali: C-228. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-228** Invio programmato in Chat (branch `feature/chat-schedule-send`, DEC-153): in una conversazione di un account reale, scrivere un messaggio con una @menzione, aprire il menu accanto alla freccia → Schedule send e scrivere l'ora tra 2 minuti (per esempio "3:45pm"): il campo si svuota e la riga "Scheduled" mostra il testo, l'ora e "Sends from this Mac; DreaMail must be open"; dopo 2 minuti il messaggio arriva in Google Chat web con la menzione e la riga sparisce; programmarne un altro, chiudere DreaMail, riaprirlo dopo l'ora (entro 10 minuti): parte all'avvio; programmarne un terzo, chiudere DreaMail e riaprirlo dopo più di 10 minuti: resta "Not sent at the scheduled time" e Retry lo invia una volta sola; Edit riporta testo e menzione nel campo vuoto e la riga resta "Paused while you edit it"; riprogrammando dal campo la riga viene sostituita, inviando dal campo sparisce, chiudendo DreaMail senza fare nulla torna programmata al riavvio; Cancel lo toglie; con un file allegato il menu è spento; disconnettendo Chat in Impostazioni le righe programmate spariscono.

## CHANGELOG.md: Unreleased

- **Schedule send in Chat.** The menu beside Send schedules a Chat message
  for later, with the same presets and typed times as mail. Scheduled
  messages show above the compose field with Edit, Send now and Cancel; an edited message stays scheduled, paused,
  until the edited text is sent or scheduled again. Google Chat has no scheduled send for apps, so this Mac sends them:
  DreaMail must be open. A message more than 10 minutes late (DreaMail was
  closed, the Mac asleep) waits as "Not sent" for Retry instead of going
  out late. Files cannot be scheduled.

## docs/registro-decisioni.md: Decisioni

| DEC-153 | **Invio programmato in Chat dal Mac, senza invii tardivi** | Come Google Chat web: "Schedule send" dal menu accanto a Invia, preset e ora scelta, una riga "Scheduled" con Edit, Send now e Cancel. L'API Chat non ha l'invio programmato, quindi il messaggio resta sul Mac, nel database cifrato, a cascata dalla conversazione (disconnessione, rimozione dell'account, interruttore spento, uscita dalla conversazione, rifiuto di Google, purga dopo 7 giorni senza permessi: "cancellato vuol dire sparito"), e parte solo con DreaMail aperto, come dice la riga. Il `messageId` è scelto alla programmazione ed è il `requestId` di ogni tentativo: un invio interrotto o ripetuto non duplica il messaggio. Ritardo: Gmail e Chat web inviano dal server e non arrivano mai in ritardo; qui un messaggio fino a 10 minuti oltre l'ora parte (avvio, risveglio, permessi letti al primo refresh), oltre resta "Not sent at the scheduled time" e lo decide l'utente (Retry, Edit, Cancel): un messaggio di chat ore dopo può dire il falso ("arrivo tra 5 minuti"). La posta programmata resta com'è. Un errore all'ora resta "Not sent" con Retry, non riprovato da solo. File esclusi: un riferimento caricato vale per l'invio subito, e tenere il file per dopo sarebbe un'altra copia su disco. Modifica: il testo con le @menzioni torna nel campo, solo se è vuoto; la riga resta, in pausa, finché il campo non viene inviato (la riga sparisce) o riprogrammato (la riga viene sostituita), o la riga non viene inviata o annullata: una modifica abbandonata non perde mai il messaggio, che al riavvio torna programmato. Le scritture sul database avvengono fuori dal thread principale; una riga illeggibile viene cancellata senza nascondere le altre. Nulla nei log, nella ricerca, in Ask AI o in MCP. Nella demo in memoria. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.94** | Aggiunta DEC-153 (invio programmato in Chat dal Mac, senza invii tardivi). |
