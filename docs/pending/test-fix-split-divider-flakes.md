# test/fix-split-divider-flakes

## docs/piano-sviluppo.md: Stato

| — | `test/fix-split-divider-flakes` | — | In corso (livello standard; sessione Opus; review ponytail e audit di sicurezza): nei test UI (`DREAMAIL_UI_TEST=1`) l'orologio della posta (`AppClock`) è fermo a mezzogiorno del giorno di avvio. Una corsa CI a cavallo della mezzanotte (47227153823, 00:00:01 UTC) aveva riordinato la lista ("Today" diventato "Yesterday") e reso non valida la riga che `ListSearchFieldUITests` teneva. L'ora di mezzogiorno lascia nello stesso giorno i messaggi demo di poche ore prima; il pannello Calendario mantiene le sue ore fisse (8:00 e 9:00). Test: `AppClockTests`. Resta aperto: il trascinamento dei divisori che a volte non si muove (`SplitDividerUITests`, `ChatPanelUITests`); sonde 47236229058 e 47242136619 senza riprodurlo, causa non trovata. |
