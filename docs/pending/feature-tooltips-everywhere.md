# feature/tooltips-everywhere

## docs/piano-sviluppo.md: Stato

| — | `feature/tooltips-everywhere` | — | Unito (livello a basso rischio): ogni controllo con una scorciatoia mostra il tooltip "Nome (scorciatoia)". Le scorciatoie con modificatori vengono dalla tabella `AppShortcut` (glifi ⌥⇧⌘), quelle a tasto singolo da `KeyBindings`; un test sui sorgenti fallisce se un controllo legato a una scorciatoia non ha il tooltip. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-140** Tooltip con scorciatoia (branch `feature/tooltips-everywhere`): passare il puntatore su ingranaggio ("Settings (⌘,)"), cerchi degli account ("Etichetta · indirizzo (⌘1…⌘9)"), Posta in arrivo unificata, Chat, Calendario, riquadro di lettura, Ask AI, Scrivi, Sincronizza, Invia e firma/cifra in compose, azioni della barra e delle righe: ogni tooltip riporta la scorciatoia. Riassegnare "Archive" a un altro tasto in Settings → Shortcuts: il tooltip mostra il nuovo tasto. VoiceOver legge le stesse etichette di prima.

## CHANGELOG.md: Unreleased

- **Tooltips with shortcuts everywhere.** Every control bound to a
  shortcut shows it on hover, as in Gmail and macOS apps ("Settings (⌘,)",
  "Archive (e)"). Shortcut text comes from the key-binding tables, so a
  rebound key shows up in the tooltip.
