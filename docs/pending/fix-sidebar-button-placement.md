# fix/sidebar-button-placement

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-button-placement` | — | Unito (livello a basso rischio; review ponytail): il pulsante sidebar torna dove stava il toggle di sistema prima di #232. Con la sidebar visibile è l'ultimo elemento della barra della colonna sidebar, contro il divisore con la colonna lista; nascosta, il primo elemento della barra principale, subito dopo i semafori. Dopo #232 stava nella colonna lista, accanto al titolo. Sempre un solo pulsante, 44 pt, ⌃⌘S e tooltip invariati. UI test che verifica la posizione dal frame nei tre layout e nei due stati, con screenshot della barra (C-205). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-205** Pulsante sidebar al posto del toggle di sistema (branch `fix/sidebar-button-placement`): in lista, tre pannelli e conversazione stretta, con la sidebar visibile il pulsante è all'estremità destra della barra della colonna sidebar, subito prima del divisore con la colonna lista, sulla riga dei semafori; con la sidebar nascosta è subito dopo i semafori, prima del titolo e di ogni altro elemento della barra; mai accanto al titolo "Inbox"; un solo pulsante, tooltip "Hide Sidebar (⌃⌘S)" / "Show Sidebar (⌃⌘S)".

## CHANGELOG.md: Unreleased

- **The sidebar button is back in its place.** With the sidebar shown it
  sits at the right end of the sidebar's part of the toolbar, against the
  divider; with the sidebar hidden, right after the window buttons. No
  longer beside the list's title.
