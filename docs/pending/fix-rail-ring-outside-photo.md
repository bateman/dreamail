# fix/rail-ring-outside-photo

## docs/piano-sviluppo.md: Stato

| — | `fix/rail-ring-outside-photo` | — | Livello basso rischio: nella barra degli account ogni cerchio è di 42 pt (era 40) con una fascia esterna fissa; la foto è sempre di 32 pt, l'anello normale di 3 pt, quello dell'account selezionato di 4 pt, e selezionare non sposta né rimpicciolisce niente. La barra è larga 66 pt (era 64). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-256** Anello della barra degli account (branch `fix/rail-ring-outside-photo`): con più account con foto, seleziona un account e poi un altro. La foto ha lo stesso diametro selezionata o no e nulla si sposta; cambia solo l'anello, più spesso se selezionato. Anche la voce "Tutti gli account" ha l'anello più spesso se selezionata. La barra è larga 66 pt e la barra laterale ne segue il bordo.

## CHANGELOG.md: Unreleased

- **The account rail's selection ring no longer shrinks the photo.** Each
  circle has a fixed outer band (42 pt, the rail is 2 pt wider): the photo
  keeps its diameter and nothing moves when an account is selected; only the
  ring gets thicker.
