# feature/thread-list-wrapping-rows

## docs/piano-sviluppo.md: Stato

| — | `feature/thread-list-wrapping-rows` | — | In revisione (livello a basso rischio; review ponytail): le righe dell'elenco si adattano alla larghezza della colonna come in Gmail web. Colonna larga: una riga come prima. Colonna stretta, tre righe: casella, pallino dei non letti e mittente col conteggio, a destra graffetta e data; oggetto a tutta larghezza troncato con "…"; anteprima con le etichette in fondo a destra; la stella nella colonna di destra, centrata sulle righe 2 e 3. Al passaggio del mouse le azioni prendono il posto di graffetta e data in entrambi i layout. Soglia (assunzione, Gmail non misurabile): tre righe sotto 607,5 pt × scala del testo, cioè quando oggetto e anteprima non hanno più 240 pt (`ThreadRowWrapping`); col riquadro di lettura affiancato (colonna 420–560 pt) le righe vanno su tre righe. Test: `ThreadRowWrappingTests`, `ThreadRowWrappingUITests` (larga e stretta, screenshot keepAlways). Prove manuali: C-207. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-207** Righe dell'elenco come Gmail (branch `feature/thread-list-wrapping-rows`): con il riquadro di lettura nascosto le righe restano su una riga (casella, stella, pallino, mittente e conteggio, etichette, oggetto e anteprima, graffetta, data); con il riquadro affiancato, o restringendo la colonna sotto circa 600 pt, passano a tre righe (mittente e data; oggetto troncato con "…"; anteprima ed etichette a destra) con la stella a destra, centrata sulle righe 2 e 3; al passaggio del mouse archivia, elimina, segna come non letto e posticipa prendono il posto di graffetta e data; densità compatta, selezione, grassetto dei non letti, menu del tasto destro, trascinamento e scorciatoie invariati; con scala del testo più grande la soglia cresce.

## CHANGELOG.md: Unreleased

- **Thread rows follow the list's width, as in Gmail.** A narrow list
  (beside the reading pane) shows each conversation on three lines: sender
  and date; subject; snippet and labels, with the star on the right. A wide
  list keeps the single line. Hovering a row puts the actions where the
  paperclip and the date were.
