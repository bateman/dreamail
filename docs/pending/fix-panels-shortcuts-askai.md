# fix/panels-shortcuts-askai

## docs/piano-sviluppo.md: Stato

| — | `fix/panels-shortcuts-askai` | — | Unito (livello a basso rischio): Ask AI passa dal gruppo di sinistra della barra al suo cerchio, subito a sinistra di quello del Calendario (in alto a destra, come Gemini in Gmail); stesso scorciatoia ⌥⌘M, stesso aiuto. Il pannello Contatti ha ⌥⌘P (Visualizza ▸ Contacts, suggerimento "Contacts (⌥⌘P)", stessa condizione del pulsante nella barra degli account). Le voci del menu Visualizza dei pannelli (Calendar, Chat, Ask AI, Contacts) hanno titolo fisso con segno di spunta se aperti (macOS rimappa per titolo: prima "Show/Hide Calendar"). Sezione "Panels" in Impostazioni → Keyboard shortcuts (sola lettura) e nella guida "?", con la riga su Impostazioni di Sistema → Tastiera → Scorciatoie → Scorciatoie app. I suggerimenti non seguono una scorciatoia rimappata in macOS (nessuna API). Test unitario (nessuna collisione) e UI. Prove manuali: C-247. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-247** Pannelli e scorciatoie (branch `fix/panels-shortcuts-askai`): la stella di Ask AI è nel cerchio a sinistra di quello del Calendario, in alto a destra, non più nella barra a sinistra; ⌥⌘M, ⌥⌘K, ⌥⌘J e ⌥⌘P aprono e chiudono Ask AI, Calendario, Chat e Contatti; il menu Visualizza ha Calendar, Chat, Ask AI, Contacts, con la spunta se aperti; Impostazioni → Keyboard shortcuts e la guida "?" mostrano la sezione Panels; in Impostazioni di Sistema → Tastiera → Scorciatoie app, aggiungere "Ask AI" per DreaMail con un'altra combinazione la fa funzionare (il suggerimento resta quello di default).

## CHANGELOG.md: Unreleased

- **Panels: Ask AI beside Calendar, one shortcut for each panel.** The Ask AI
  button moves from the left toolbar group to its own circle just left of
  Calendar's, at the window's top right (⌥⌘M, unchanged). Contacts gets ⌥⌘P
  (View ▸ Contacts, and in the rail button's tooltip). The View menu lists
  Calendar, Chat, Ask AI and Contacts under fixed names with a checkmark while
  open, so macOS can remap them by name; Settings → Keyboard shortcuts and the
  "?" help list them under "Panels". Tooltips keep showing the default key
  when it is remapped in System Settings.
