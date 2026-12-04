# fix/sidebar-toggle-shortcut

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-toggle-shortcut` | — | Unito (livello a basso rischio): ⌃⌘S nasconde e mostra la sidebar, voce "Hide Sidebar" / "Show Sidebar" nel menu View, con la stessa animazione di ← e →. Il tasto sta nella tabella `AppShortcut` e nel foglio "?"; ← e → restano. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-143** Scorciatoia sidebar (branch `fix/sidebar-toggle-shortcut`): ⌃⌘S nasconde e mostra la sidebar da lista, conversazione e campo di ricerca; il menu View mostra "Hide Sidebar ⌃⌘S" o "Show Sidebar ⌃⌘S" secondo lo stato; "?" elenca la scorciatoia. Il tooltip del pulsante nativo della barra è del sistema e non mostra il tasto: verificare.

## CHANGELOG.md: Unreleased

- **Sidebar shortcut.** ⌃⌘S hides and shows the sidebar from anywhere in
  the main window, as in Mail and Finder. View ▸ Hide Sidebar / Show
  Sidebar carries it; ← and → work as before.
