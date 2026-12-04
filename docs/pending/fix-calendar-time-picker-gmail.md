# fix/calendar-time-picker-gmail

## docs/piano-sviluppo.md: Stato

| — | `fix/calendar-time-picker-gmail` | — | Unito (livello low risk; sessione Sonnet; review ponytail full): nell'editor degli eventi del pannello Calendar i chip dell'ora di inizio e di fine non aprono più un menu di sistema ma, come Google Calendar in Gmail sul web, sono scrivibili ("9:10", "910", "9pm": Invio o l'uscita dal campo accetta e normalizza, un testo non valido rimette l'ora di prima) e aprono un popover sotto il chip, alto circa 5 righe e scorrevole, già scorso sull'ora selezionata (evidenziata; il mouse evidenzia le altre righe); frecce su/giù, Invio, Esc. Ora nel formato del Mac (24 ore: "08:00"). La lista della fine parte dall'inizio e mostra la durata; la durata si conserva cambiando l'inizio; fusi, giornata intera e ricorrenza invariati. Solo interfaccia: nessuna rete, scope o dato salvato. Controllo manuale: C-142. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-142** Pannello Calendar, selettore dell'ora come Google Calendar in Gmail (branch `fix/calendar-time-picker-gmail`), con `DREAMAIL_CALENDAR = YES` e un account con Calendar, confrontando con l'editor di Google Calendar in Gmail sul web: (1) nell'editor di un evento, un clic sul chip dell'ora di inizio apre un popover sotto il chip, alto circa 5 righe, scorso sull'ora selezionata, che è evidenziata; il passaggio del mouse evidenzia le altre righe; la lista scorre fino a mezzanotte; (2) scegliere un orario cambia l'inizio e la fine si sposta con la stessa durata; (3) la lista dell'ora di fine parte dall'inizio e mostra la durata accanto a ogni orario; (4) frecce su/giù spostano l'evidenziazione (e scrivono l'ora nel chip), Invio sceglie, Esc chiude e rimette l'ora di prima; (5) scrivendo "9:10", "910" o "9pm" nel chip e premendo Invio (o cliccando altrove) l'ora è accettata e mostrata normalizzata; un testo come "abc" rimette l'ora di prima; (6) con il Mac a 24 ore le ore hanno lo zero davanti ("08:00"), a 12 ore sono "8:00 AM"; (7) fuso orario, giornata intera e ricorrenza si comportano come prima.

## CHANGELOG.md: Unreleased

- **The Calendar event editor's time chips work as Gmail's.** The start and
  end times can be typed ("9:10", "910", "9pm"; Return or leaving the field
  takes the time, text that is not a time puts the old one back) and open a
  short list under the chip, already on the selected time, with the
  length next to each end time. Up, Down, Return and Esc work in the list.
  Times follow the Mac's 12 or 24-hour setting ("08:00").
