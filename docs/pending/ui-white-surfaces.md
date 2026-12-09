# ui/white-surfaces

## docs/piano-sviluppo.md: Stato

| — | `ui/white-surfaces` | — | Unito (livello basso rischio): tema chiaro come Gmail web: selettore etichette, tavolozza comandi e selettore rinvio sono schede bianche piene con ombra e senza velo scuro sulla finestra; i pannelli Ask AI, Chat e Contatti sono bianchi. Il clic fuori chiude ancora. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-266** Superfici bianche (branch `ui/white-surfaces`): in tema chiaro e in tema scuro apri il selettore etichette, la tavolozza comandi, il selettore rinvio e i pannelli Ask AI, Chat e Contatti: le schede sono piene (bianche in chiaro, scure in scuro) con ombra, la finestra non si scurisce, nei pannelli le schede interne (conferma Ask AI, campo di scrittura) si distinguono dal fondo, e un clic fuori dalla scheda chiude l'overlay.

## CHANGELOG.md: Unreleased

- **White menus and side panels, as in Gmail.** In the light theme the label
  picker, the command palette and the snooze picker are solid white cards
  with a shadow and no longer dim the window; the Ask AI, Chat and Contacts
  panels are white. Clicking outside still closes the pickers. Dark mode
  keeps its dark surfaces.
