# compose/send-archive-shortcut

## docs/piano-sviluppo.md: Stato

| — | `compose/send-archive-shortcut` | — | Unito (livello a basso rischio): "Send + archive" ha la scorciatoia ⌥⌘↩ (Gmail non ne documenta una) e il tooltip "Send and archive (⌥⌘↩)", come gli altri pulsanti. Stessa azione e stesse regole di abilitazione del pulsante; con il pulsante nascosto (impostazione Hide, nuovo messaggio, inoltro) il tasto non fa nulla. Elencata nella guida "?" delle scorciatoie. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-291** Scorciatoia Send + archive (branch `compose/send-archive-shortcut`): con Settings → General → "Send and Archive" su Show, in una risposta ⌥⌘↩ invia e archivia la conversazione; il tooltip del pulsante dice "Send and archive (⌥⌘↩)". Con Hide, in un nuovo messaggio o in un inoltro ⌥⌘↩ non fa nulla; ⌘↩ invia senza archiviare, ⇧⌘↩ apre ancora la composizione affiancata.

## CHANGELOG.md: Unreleased

- **Send + archive has a shortcut.** In a reply, with Settings → General →
  "Send and Archive" on Show, ⌥⌘↩ sends and archives, and the button's
  tooltip names it. With the button hidden the keys do nothing.
