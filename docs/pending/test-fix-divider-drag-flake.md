# test/fix-divider-drag-flake

## docs/piano-sviluppo.md: Stato

| — | `test/fix-divider-drag-flake` | — | In corso (livello basso rischio; sessione Opus; review ponytail): il primo trascinamento del divisore barra laterale \| lista a volte non lo sposta (`ChatPanelUITests:242`, run 47310330721; `SplitDividerUITests:76`, run 47182704240; `ChatPanelUITests:242`, run 47191252632). Nei tre video dei fallimenti la finestra è key, il puntatore arriva sul divisore con il cursore di ridimensionamento e si sposta di 30 pt, ma nessun pixel dell'app cambia. Sonda temporanea nell'app (notifiche dello split, assestamento del divisore 1, vista colpita dal mouse down) per dimostrare la causa. |
