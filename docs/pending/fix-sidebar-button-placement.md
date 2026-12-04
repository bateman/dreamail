# fix/sidebar-button-placement

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-button-placement` | — | Unito (livello a basso rischio; review ponytail): il pulsante sidebar torna dove macOS mette il toggle di sistema, subito dopo i semafori. Con la sidebar visibile è l'elemento iniziale della barra della colonna sidebar; nascosta, l'elemento iniziale della barra principale, all'inizio della colonna successiva. Dopo #232 stava nella colonna lista, accanto al titolo. Sempre un solo pulsante, 44 pt, ⌃⌘S e tooltip invariati. UI test che verifica la posizione dal frame nei tre layout e nei due stati, con screenshot della barra (C-205). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-205** Pulsante sidebar accanto ai semafori (branch `fix/sidebar-button-placement`): in lista, tre pannelli e conversazione stretta, con la sidebar visibile il pulsante è nella barra della colonna sidebar subito a destra dei tre pulsanti della finestra, come in Mail e nel Finder; con la sidebar nascosta è ancora subito dopo i semafori, prima del titolo e di ogni altro elemento della barra; mai accanto al titolo "Inbox"; un solo pulsante, tooltip "Hide Sidebar (⌃⌘S)" / "Show Sidebar (⌃⌘S)".

## CHANGELOG.md: Unreleased

- **The sidebar button is back beside the window buttons.** As in Mail
  and Finder, it sits right after the three window buttons, in the
  sidebar's part of the toolbar when the sidebar shows, and at the start
  of the toolbar when it is hidden; no longer beside the list's title.
