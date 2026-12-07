# fix/more-menu-screenshot-fallback

## docs/piano-sviluppo.md: Stato

| — | `fix/more-menu-screenshot-fallback` | — | Unito (livello a basso rischio): il test del menu «Altro» legge dallo schermo il menu aperto quando l'albero di accessibilità non lo elenca; controlli di pixel con prove sintetiche. |

## CHANGELOG.md: Unreleased

- **UI test of the More menu no longer flakes on CI.** When the accessibility
  tree does not list the open menu, the test checks its icons and title
  column from a screenshot instead (test-only change).
