# fix/held-escape

## docs/piano-sviluppo.md: Stato

| — | `fix/held-escape` | — | Unito (livello basso rischio): tenere premuto Esc (o un secondo Esc a ripetizione automatica) dopo aver chiuso un dialogo, ad esempio la modifica di un'etichetta della barra laterale, non scala più la catena di Esc fino a nascondere il pannello di lettura. Il monitor dei tasti ignora gli Esc ripetuti (`isARepeat`), come già per Invio nel selettore etichette. Nessun test unitario: la decisione è una sola condizione su `NSEvent`; coperto dalla prova manuale C-265. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-265** Esc tenuto premuto dopo un dialogo (branch `fix/held-escape`): nella barra laterale scegliere "Modifica" su un'etichetta, tenere premuto Esc per un secondo. Il dialogo si chiude e il pannello di lettura (e la selezione) restano com'erano. Un nuovo Esc, premuto dopo aver rilasciato il tasto, chiude il pannello come prima.

## CHANGELOG.md: Unreleased

- **Holding Esc no longer closes the reading pane.** Cancelling a dialog
  such as the sidebar label editor with a held Esc used to let the key
  repeat reach the mailbox and hide the reading pane. Repeated Esc presses
  are now ignored there, as in Gmail.
