# fix/calendar-menu-open-icon

## docs/piano-sviluppo.md: Stato

| — | `fix/calendar-menu-open-icon` | — | Unito (livello basso rischio; review ponytail): `CalendarPanelGmailParityUITests.testTheEventMenuHasAnIconOnEveryItem` falliva su main (run 47454361930) con "Open" a 17 pt invece di 36. L'app è corretta: lo screenshot del menu mostra l'icona di "Open" allineata alle altre. Il ritaglio della prima voce include l'angolo arrotondato del menu, segnato a x = 0 su alcuni runner: il test lo prendeva per l'icona e l'icona per il titolo. Correzione nel test: i segni sul bordo sinistro della voce (sotto 2 pt) non contano; gli altri controlli restano. |
