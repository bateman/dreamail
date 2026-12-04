# fix/sidebar-button-and-draft-notice

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-button-and-draft-notice` | — | Unito (bozze; livello standard; review ponytail e audit di sicurezza): nella barra c'è un solo pulsante sidebar, il nostro, con il tooltip "Hide Sidebar (⌃⌘S)" / "Show Sidebar (⌃⌘S)"; il pulsante di sistema di `NavigationSplitView` è tolto sulla colonna della sidebar, dove Apple lo documenta, oltre che sullo split view. UI test che conta i pulsanti e legge il tooltip nei tre layout, sidebar visibile e nascosta. Bozze con un destinatario non valido: nessun avviso al salvataggio, il chip rosso resta anche dopo un riavvio (DEC-130, C-147 aggiornati). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-148** Un solo pulsante sidebar (branch `fix/sidebar-button-and-draft-notice`): in lista, tre pannelli e conversazione stretta, con la sidebar visibile e nascosta, nella barra c'è un solo pulsante sidebar; il tooltip dice "Hide Sidebar (⌃⌘S)" o "Show Sidebar (⌃⌘S)" secondo lo stato; nessun "Hide Sidebar" senza scorciatoia.

## CHANGELOG.md: Unreleased

- **One sidebar button.** The system sidebar button no longer shows next
  to DreaMail's own in the toolbar; the one left reads "Hide Sidebar
  (⌃⌘S)" / "Show Sidebar (⌃⌘S)" in every layout.
