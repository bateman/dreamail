# fix/compose-toolbar-hover

## docs/piano-sviluppo.md: Stato

| — | `fix/compose-toolbar-hover` | — | Unito (livello a basso rischio): barra inferiore della finestra di scrittura come Gmail: icone in colore normale, cerchio al passaggio e mano, ordine scelto in Impostazioni, menu "Altre opzioni" al posto dell'ultima icona tagliata. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-243** Barra di scrittura (branch `fix/compose-toolbar-hover`): le icone in basso (graffetta, link, penna, Snippets, scintilla, B, I, S, </>, #, citazione, cestino) hanno il colore normale e non sembrano disattivate; al passaggio compare un cerchio tondo e il cursore diventa la mano; i suggerimenti restano. In Impostazioni → Aspetto → "Compose toolbar" trascina una riga con la maniglia: la barra segue l'ordine (e "Reset toolbar order" lo ripristina). In una finestra stretta le ultime icone vanno nel menu "…" invece di essere tagliate.

## CHANGELOG.md: Unreleased

- **Compose toolbar as in Gmail.** The bottom bar icons of a new message use the
  normal label colour (they looked disabled), show a round grey background and
  the hand cursor under the pointer, and keep their tooltips. Buttons that do
  not fit in a narrow card (the last one, Quote, was cut off) go into a "…"
  "More options" menu. Settings → Appearance → Compose toolbar: drag a row by
  its handle (or use VoiceOver's Move up / Move down) to reorder the buttons;
  the toolbar follows, and "Reset toolbar order" restores the default.
