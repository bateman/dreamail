# compose/help-me-schedule

## docs/piano-sviluppo.md: Stato

| — | `compose/help-me-schedule` | — | Unito (livello standard): "Help me schedule" nel menu "⋮" della composizione (punto 13 f, f-bis, f-ter, f-quater, f-quinquies), solo con Google Calendar attivo e collegato per l'account del mittente. La finestra "Meeting with <nome>" mostra la settimana del calendario (eventi dei calendari mostrati nel pannello), durata, fuso orario di un ospite, schede Guests e Times, orari proposti con un clic sull'orario libero e "Propose N times"; parte con quattro orari liberi suggeriti nei giorni lavorativi successivi. Nel corpo entra la scheda di Gmail (fuso orario, giorni, orari, "View in Calendar"), inviata come tabella HTML con stili in linea e come testo nella parte text/plain; ogni orario apre la pagina di creazione evento di Google Calendar già compilata. La barra della scheda: durata, "Custom dates", "T" (in testo), "⋮" con "Suggest times you're available", matita (riapre la finestra). DEC-188, DEC-189, DEC-190. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-280** Help me schedule (branch `compose/help-me-schedule`, DEC-188, DEC-189, DEC-190), con Google Calendar collegato: in un nuovo messaggio "⋮" → "Help me schedule" apre "Meeting with <il tuo nome>" sulla settimana del primo orario suggerito, con i tuoi eventi e quattro orari tratteggiati in verde liberi nei prossimi giorni lavorativi (circa 10:00 e 14:00). Un clic su un orario libero ne aggiunge uno, la × lo toglie; la scheda Times li elenca; "Add guest time zone" aggiunge la colonna delle ore del fuso scelto. "Propose N times" mette la scheda nel corpo, sopra la firma. Un clic sulla scheda mostra la barra: "60 min ▾" cambia la durata, "Custom dates ▾" → "Suggested times" suggerisce di nuovo, "T" la trasforma in testo con un link per orario, la matita riapre la finestra, la × (o Canc con la scheda selezionata) la toglie e ⌘Z la riporta. Inviato a un indirizzo Outlook o Apple Mail: la scheda appare come in Gmail; un clic su un orario apre Google Calendar con l'evento "Meeting with <nome>" a quell'ora e te come invitato; "Mostra originale" ha anche la parte text/plain con gli orari e i link. Una bozza chiusa e riaperta ritrova la scheda. Con Google Calendar spento o non collegato la voce non c'è; in Plain text mode "Propose" inserisce il testo.

## CHANGELOG.md: Unreleased

- **Help me schedule.** With Google Calendar connected, "⋮" → "Help me
  schedule" in compose opens a "Meeting with …" window on your week: it
  suggests free times in the next working days, and you can add times by
  clicking free time, remove them, change the length, add guests and show
  a guest's time zone. "Propose N times" puts Gmail's card in the message:
  each time opens Google Calendar with the meeting filled in for the
  recipient, and mail clients without Gmail get the same card, or the
  times as text. Click the card for its toolbar: length, suggested or
  custom dates, "T" to turn it into text, × to remove it (Delete also
  removes a selected card; ⌘Z brings it back), and the pencil to edit the
  times.

## docs/registro-decisioni.md: Decisioni

| DEC-188 | **Help me schedule con il solo Google Calendar** | In Gmail la funzione è di Gemini; in DreaMail basta l'interruttore di Calendar e un account con Calendar collegato (anche solo libero/occupato), senza AI (richiesta del proprietario); la scelta degli orari dal testo della mail con l'AI non è inclusa. Gli orari suggeriti sono quattro, al massimo due al giorno (dalle 10:00 la mattina, dalle 14:00 il pomeriggio, poi la mezz'ora libera più vicina), nei giorni lavorativi dal giorno dopo e nell'orario 9:00–17:00, calcolati sulla cache del pannello laterale (finestra −7/+30 giorni): eventi tutto il giorno, segnati "libero" o rifiutati non occupano. La scheda sta dopo il testo e prima della firma, non al punto del cursore come in Gmail; nell'editor non è testo ma uno stato della composizione, che la bozza salva come blocco Markdown recintato e ritrova alla riapertura. Il fuso orario dell'ospite appare solo nella griglia della finestra, non nella scheda. Motivo: l'editor di DreaMail è Markdown e non contiene oggetti; Calendar dà già gli orari occupati. |
| DEC-189 | **Un orario della scheda apre Google Calendar già compilato** | Ogni orario inviato è un link a `calendar.google.com/calendar/render?action=TEMPLATE` con il titolo "Meeting with <mittente>", inizio e fine in UTC e come invitati il mittente e gli ospiti della scheda Guests; "View in Calendar" apre la settimana del primo orario nel Google Calendar del destinatario. Nulla viene prenotato né scritto nel calendario del mittente: l'invito parte quando il destinatario salva l'evento. La parte HTML è una tabella con stili in linea, la parte text/plain elenca gli orari come `orario <link>`; "T" ("Change to text format") mette nel corpo lo stesso testo in Markdown. Motivo: Gmail usa un suo flusso di prenotazione che l'API di Calendar non offre; un link di Google Calendar funziona da qualsiasi client. |
| DEC-190 | **Barra della scheda senza "Create a booking page"** | La barra mostra durata, "Custom dates ▾" (Suggested times / Custom dates…, che apre la finestra), "T", "⋮" con la sola voce "Suggest times you're available" spuntata, la × "Remove" e la matita. "Create a booking page" di Gmail è omesso (decisione del proprietario): l'API di Calendar non crea pagine di prenotazione. Cambiare la durata suggerisce di nuovo gli orari suggeriti e mantiene l'inizio di quelli scelti a mano. La × "Remove" della barra, o Canc/Backspace con la scheda selezionata, la toglie come in Gmail; ⌘Z la riporta; bozze e invii successivi non la contengono. Motivo: nessuna funzione che DreaMail non possa svolgere. |

## docs/registro-decisioni.md: Versioni

| 2026-12-09 | **1.16** | Aggiunte DEC-188 (Help me schedule con il solo Calendar), DEC-189 (orari come link di Google Calendar), DEC-190 (niente "Create a booking page"). |
