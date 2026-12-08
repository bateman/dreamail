# fix/rail-ring-outside-photo

## docs/piano-sviluppo.md: Stato

| — | `fix/rail-ring-outside-photo` | — | Livello basso rischio: l'anello dell'account selezionato nella barra degli account non rimpicciolisce più la foto; l'anello più spesso (3,5 pt) prende lo spazio dell'intervallo, la foto resta di 32 pt. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-256** Anello della barra degli account (branch `fix/rail-ring-outside-photo`): con più account con foto, seleziona un account e poi un altro. La foto ha lo stesso diametro selezionata o no; cambia solo l'anello (più spesso se selezionato). Il cerchio e la spaziatura della barra sono invariati.

## CHANGELOG.md: Unreleased

- **The account rail's selection ring no longer shrinks the photo.** The
  selected account's thicker ring is drawn around the photo, which keeps the
  same diameter selected or not.
