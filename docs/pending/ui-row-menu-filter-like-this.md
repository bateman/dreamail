# ui/row-menu-filter-like-this

## docs/piano-sviluppo.md: Stato

| — | `ui/row-menu-filter-like-this` | — | Unito (livello basso rischio): il menu contestuale di una riga della lista ha "Filter messages like this", dopo "Find emails from …". |

## docs/piano-sviluppo.md: Prove

- ☐ **C-292** "Filter messages like this" nel menu del tasto destro di una riga (branch `ui/row-menu-filter-like-this`): dopo "Find emails from …", stessa icona del menu ⋮ del messaggio; apre l'editor dei filtri con il campo From già compilato dal messaggio più recente non bozza. Non compare su più righe selezionate né senza indirizzo del mittente. Richiesta esplicita del proprietario: il menu della lista di Gmail non ha questa voce (nessuna DEC).

## CHANGELOG.md: Unreleased

- **Filter messages like this from the list.** The right-click menu of a
  conversation row has "Filter messages like this" after "Find emails from …",
  as the message menu in the reading pane does. Gmail's own list menu does not
  have it.
