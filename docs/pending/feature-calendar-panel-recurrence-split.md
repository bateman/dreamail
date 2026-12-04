# feature/calendar-panel-recurrence-split

## docs/piano-sviluppo.md: Stato

| — | `feature/calendar-panel-recurrence-split` | — | Unito (calendario PR 5; livello standard; sessione Opus; review ponytail e audit di sicurezza): dietro `DREAMAIL_CALENDAR`, "This and following events" per modifica, eliminazione e trascinamento di un evento ricorrente, come Google Calendar sul web: non sul primo evento della serie, solo per l'organizzatore, mai per l'RSVP. La serie si divide: prima una nuova serie dall'occorrenza con le modifiche, poi la regola originale finisce prima dell'occorrenza (`UNTIL` in UTC per gli eventi a orario, data per quelli di giornata intera; `COUNT` ricalcolato nella nuova serie; il giorno della settimana o del mese segue lo spostamento). Se la seconda scrittura fallisce la nuova serie viene eliminata: mai due serie sugli stessi giorni. Le occorrenze eliminate dopo la divisione restano eliminate; quelle modificate a parte perdono le modifiche, e il dialogo lo dice prima di Save con il loro numero (DEC-126). Controllo manuale: C-XXX. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-XXX** Pannello Calendar, "This and following events" (branch `feature/calendar-panel-recurrence-split`, DEC-126; completa il punto 5 di C-123, che diceva che la scelta sarebbe arrivata con la PR 5), con `DREAMAIL_CALENDAR = YES`, un account reale con Calendar collegato e un secondo indirizzo che riceve la posta, confrontando con Google Calendar sul web: (1) modifica, eliminazione e trascinamento di un evento ricorrente proprio chiedono "This event" / "This and following events" / "All events"; la seconda scelta manca sul primo evento della serie e su una serie di cui si è solo invitati; su una serie settimanale propria con un invitato, cambiare titolo e ora dal terzo evento: sul web la serie originale finisce prima di quell'evento, una nuova serie parte da lì con titolo e ora nuovi, l'invitato riceve un aggiornamento e un nuovo invito ("Send"), nulla con "Don't send"; ripetere spostando l'evento al giorno dopo: la nuova serie cade nel nuovo giorno della settimana; una serie "per 10 volte": la nuova serie ha le occorrenze rimaste e il totale resta 10; una serie di giornata intera; un'occorrenza eliminata dopo il punto di divisione resta eliminata; annotare cosa succede sul web a un'occorrenza modificata a parte dopo il punto di divisione (DreaMail la toglie se Google la tiene ancora) e se la serie originale perde le occorrenze modificate prima del punto; eliminare con "This and following events": dopo i 10 s di "Undo" spariscono quell'evento e i successivi, sul web restano i precedenti; con il Wi-Fi spento al momento di Save non si scrive nulla.

## CHANGELOG.md: Unreleased

- **"This and following events" for recurring events in the Calendar
  panel (behind the Calendar build switch).** As in Google Calendar on
  the web, editing, dragging or deleting an event of a series now offers
  "This and following events" next to "This event" and "All events"
  (not on the series' first event). The series is split: the original
  ends before that event and a new series starts from it with your
  changes; guests are invited to the new series again. If Google refuses
  the second step, the new series is removed again, so the same days
  never end up in two series. Deleted events after the split stay
  deleted.

## docs/registro-decisioni.md: Decisioni

| DEC-126 | **Pannello Calendar: "This and following events" divide la serie, con avviso sulle occorrenze modificate** | Come Google Calendar sul web, modifica, trascinamento ed eliminazione di un evento ricorrente offrono "This and following events" (non sul primo evento della serie, mai per l'RSVP). L'API non ha un'operazione per questo: la serie si divide. Ordine: prima `events.insert` della nuova serie dall'occorrenza con le modifiche, poi `events.patch` della sola `recurrence` della serie originale con `UNTIL` subito prima dell'occorrenza (UTC un secondo prima per gli eventi a orario, la data del giorno prima per quelli di giornata intera; `COUNT` tolto e ricalcolato nella nuova serie), sotto l'ETag del master. Se la patch fallisce la nuova serie viene eliminata (stesso `sendUpdates`): mai due serie sugli stessi giorni; un esito incerto (timeout, 5xx) si verifica rileggendo il master. Le occorrenze eliminate dopo il punto di divisione restano eliminate (EXDATE nella nuova serie). Le occorrenze modificate a parte dopo il punto **non** conservano le modifiche: Google sul web le conserva "in many cases" (blog Google Developers, dicembre 2013), ma via API ricostruirle vorrebbe dire una scrittura e una notifica per occorrenza, con altri stati intermedi. Perciò, prima di qualunque scrittura, il dialogo dice quante occorrenze successive hanno modifiche proprie che non saranno conservate; dopo la divisione quelle che Google elenca ancora sotto la serie originale vengono eliminate con `sendUpdates=none`, per non mostrarle accanto alla nuova serie. Da verificare su C-123 cosa fa Google con esse. Decisione della sessione del 04/12/2026, chiesta dall'orchestratore, da confermare dal proprietario. |

## docs/registro-decisioni.md: Versioni

| 2026-12-04 | **0.68** | Aggiunta DEC-126: "This and following events" nel pannello Calendar divide la serie (nuova serie, poi `UNTIL` sulla originale, annullamento se la seconda scrittura fallisce); il dialogo avvisa quando le occorrenze successive modificate a parte perderanno le modifiche. |
