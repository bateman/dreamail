# fix/signature-dark-appearance

## docs/piano-sviluppo.md: Stato

| — | `fix/signature-dark-appearance` | — | Unito (livello a basso rischio): la firma nella finestra di scrittura e l'anteprima in Impostazioni → Firme non stanno più su un rettangolo bianco in aspetto scuro: sfondo trasparente, testo e link come nel corpo del messaggio, in scuro stessa regola della lettura (`HTMLBodyDarkMode`: testo chiaro, link azzurri; in chiaro i colori della firma restano). La mail inviata non cambia. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-245** Firma in aspetto scuro (branch `fix/signature-dark-appearance`): con aspetto scuro, nuovo messaggio con una firma predefinita: la firma non ha il rettangolo bianco, il testo è leggibile e i link hanno il colore dei link; anche con una firma Gmail con testo nero esplicito (in scuro diventa chiaro, come nella lettura). In Impostazioni → Firme l'anteprima segue l'aspetto. Con aspetto chiaro tutto resta come prima. Il messaggio inviato ha la firma identica a prima.

## CHANGELOG.md: Unreleased

- **Signature in dark appearance.** The signature in a new message, and its
  preview in Settings → Signatures, no longer sit on a white box in dark
  appearance: they show on the surface behind them, in the body's text and
  link colours, as Gmail does. In dark, text is light and links blue, as in
  the reading pane; in light the signature's own colours show. The message
  that is sent is unchanged.
