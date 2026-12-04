# fix/sidebar-toggle-tooltip

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-toggle-tooltip` | — | In revisione (livello a basso rischio): il pulsante sidebar della barra è nostro (`sidebar.left`), tooltip "Hide Sidebar (⌃⌘S)" / "Show Sidebar (⌃⌘S)", stessa azione e animazione di ⌃⌘S e ←/→; il pulsante di sistema è tolto nei tre layout. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-145** Pulsante sidebar (branch `fix/sidebar-toggle-tooltip`): in tutti e tre i layout il pulsante sta nella stessa posizione del vecchio, il tooltip mostra la scorciatoia, clic e ⌃⌘S nascondono e mostrano la sidebar, ⌃⌘S funziona con il focus nella lista e nel pannello di lettura.

## CHANGELOG.md: Unreleased

- **Sidebar button.** Its tooltip now reads "Hide Sidebar (⌃⌘S)" /
  "Show Sidebar (⌃⌘S)".
- **Tooltips.** Compose's Send button reads "Send (⌘↩)" and the arrow
  beside it "More send options". The OpenPGP key list (details, delete) and
  the search filter chips (back, remove) now have tooltips too.
