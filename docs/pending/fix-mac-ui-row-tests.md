# fix/mac-ui-row-tests

## docs/piano-sviluppo.md: Stato

| — | `fix/mac-ui-row-tests` | — | Unito (livello a basso rischio, solo test): quattro test UI passavano su CI (schermo 1024 pt, 1x) e fallivano su un Mac con schermo più grande, dove la finestra apre tre pannelli. Le azioni al passaggio del mouse fissano l'elenco largo su una riga, come su CI (`DREAMAIL_THREE_PANE_MIN_WIDTH`): l'elenco stretto va su tre righe con la stella a destra, già coperto da `ThreadRowWrappingUITests`. Il chip dell'etichetta e i riquadri degli allegati, fuori vista nel pannello stretto, si raggiungono scorrendo il pannello invece dell'elemento senza punto di clic. Il test delle righe su tre righe sposta il puntatore fuori dall'elenco all'avvio: un puntatore lasciato su una riga da un test precedente la metteva in hover e ne nascondeva la data. Nessuna modifica all'app. |
