# feature/calendar-event-editor-gmail

## docs/piano-sviluppo.md: Stato

| — | `feature/calendar-event-editor-gmail` | — | Unito (pannello Calendar; livello standard; sessione Opus; review ponytail e audit di sicurezza): dietro `DREAMAIL_CALENDAR`, l'editor dell'evento come il dettaglio rapido di Google Calendar in Gmail sul web: titolo grande senza bordo con sottolineatura al focus, poi una riga per campo con l'icona grigia in una colonna fissa e divisori (data e orari come chip cliccabili con selettore compatto, "All day", fuso orario come link, menu "Does not repeat"; ospiti come chip; Google Meet; luogo; descrizione in un riquadro; calendario con pallino colore), Save blu in basso a destra. Ospiti come chip con la x (Invio, virgola, Tab, incolla di un elenco), autocompletamento dai contatti già in cache, chip in errore per gli indirizzi non validi; restano il limite di ospiti e la validazione. Icone SF Symbols nel menu del tasto destro su un evento. Il link Meet "pending" viene riletto finché Google lo crea, invece di aspettare il refresh di 5 minuti (DEC-127). Descrizione in testo semplice (niente barra B/I/U: DreaMail non scrive descrizioni HTML). Controllo manuale: C-141. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-141** Pannello Calendar, editor come Google Calendar in Gmail (branch `feature/calendar-event-editor-gmail`, DEC-127), con `DREAMAIL_CALENDAR = YES` e un account reale con Calendar collegato, confrontando con il dettaglio rapido di Google Calendar in Gmail sul web: (1) il tasto destro su un evento mostra le icone accanto a Open, Edit event, Delete event (o Remove from calendar) e, per un invito, Yes / No / Maybe; (2) "+" e il clic su uno spazio vuoto aprono l'editor: titolo senza bordo con la linea blu al focus, data e orari come chip (la data apre il mese, gli orari un elenco ogni 15 minuti con la durata), "All day", fuso orario come link, "Does not repeat" con "Weekly on <giorno>" ecc.; righe con icona grigia e divisori; Save blu in basso a destra; (3) ospiti: un indirizzo seguito da Invio, virgola o Tab diventa un chip con la x; incollare "a@…, b@… c@…" crea tre chip; un indirizzo non valido è un chip rosso e Save resta spento; le prime lettere di un mittente noto lo suggeriscono; il limite di ospiti resta; (4) creare un evento con "Add Google Meet video conferencing": dopo Save il popover mostra "Join with Google Meet" entro pochi secondi, senza Refresh, e il link sul web è lo stesso; lo stesso aggiungendo Meet a un evento esistente; (5) un evento "Weekly on <giorno>" creato da qui compare con le occorrenze anche sul web, nel giorno giusto anche con un fuso diverso da quello del Mac; (6) cambiare il fuso di un evento singolo proprio: sul web l'evento ha il nuovo fuso e lo stesso istante; su un evento ricorrente il link è spento; (7) modifica di un evento con ospiti: il prompt Send / Don't send, l'ETag (modifica concorrente sul web → "This event changed in Google Calendar") e "This and following events" funzionano come prima.

## CHANGELOG.md: Unreleased

- **The Calendar panel's event editor looks like Google Calendar's in
  Gmail (behind the Calendar build switch).** A large title, then one
  row per field with an icon: date and times as chips that open a
  month grid or a list of times, All day, the time zone as a link, a
  "Does not repeat" menu for new events, guests, Google Meet, location,
  description and calendar, with a blue Save at the bottom right.
  Guests are chips: Return, a comma or Tab makes one, a pasted list
  makes one each, contacts are suggested as you type, and an address
  that is not valid is shown in red. The event's right-click menu now
  has icons. A Google Meet link added on Save now shows as soon as
  Google has made it, instead of after the next refresh.

## docs/registro-decisioni.md: Decisioni

| DEC-127 | **Pannello Calendar: editor come Google Calendar in Gmail; ricorrenza solo per i nuovi eventi; link Meet riletto dopo Save** | L'editor segue il dettaglio rapido di Google Calendar in Gmail sul web (righe con icona e divisori, chip di data e orario, ospiti come chip con autocompletamento dai contatti già in cache, nessuna chiamata di rete o scope nuovi). (1) **Ricorrenza**: il menu "Does not repeat" (Daily, Weekly on …, Monthly on the … , Annually on …, Every weekday) vale solo per un evento nuovo, scritto come una riga `RRULE` in `events.insert` con il giorno della settimana nel fuso dell'evento; dopo la creazione l'account si rilegge per le occorrenze. Su un evento esistente il menu è spento ("Custom…" per una serie, la cui regola non è in cache): cambiare la ricorrenza si fa in Google Calendar. (2) **Fuso**: il link cambia il fuso di un evento a orario nuovo o singolo, mantenendo lo stesso istante; spento e rifiutato su un evento ricorrente. (3) **Meet**: l'API pubblica crea il link solo con `events.insert`/`patch` (`conferenceData.createRequest`, già inviato) e può rispondere "pending"; prima di Save non c'è un link da mostrare senza uno scope nuovo (Meet REST API), quindi l'editor dice che il link arriva al salvataggio. Il motivo per cui il link "mancava" era che uno stato "pending" non veniva riletto fino al refresh successivo (5 minuti): ora l'evento si rilegge con `events.get` dopo 1, 2, 4, 8 e 15 s finché Google ha il link o lo rifiuta, senza sovrascrivere una scrittura successiva del pannello (ETag). (4) **Descrizione**: testo semplice, senza barra di formattazione, perché DreaMail non scrive descrizioni HTML (una descrizione formattata resta in sola lettura). Decisione della sessione del 04/12/2026, chiesta dall'orchestratore, da confermare dal proprietario. |

## docs/registro-decisioni.md: Versioni

| 2026-12-04 | **0.69** | Aggiunta DEC-127: editor del pannello Calendar come Google Calendar in Gmail; ricorrenza solo per gli eventi nuovi; fuso modificabile tranne sugli eventi ricorrenti; link Meet "pending" riletto dopo Save; descrizione in testo semplice. |
