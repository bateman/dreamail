# test/move-to-inbox-filter-step

## docs/piano-sviluppo.md: Stato

| — | `test/move-to-inbox-filter-step` | — | Livello basso, solo test: `MoveToInboxUITests` chiude di nuovo il menu della riga con Esc prima del passaggio del mouse (il menu che svanisce restava nell'albero di accessibilità e il passaggio del mouse non mostrava "Move to Inbox", run 48547485642); la prova di "Filter messages like this" (#393) è un passo a sé, alla fine. Stabilizzato anche `InlineSuggestionsTests.testDebounceSendsOneRequestForTheLastInput`: attesa di 2 s invece di 200 ms, che un runner lento superava prima del controllo "nothing is sent before the pause" (run 48554080527). |
