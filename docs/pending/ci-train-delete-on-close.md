# ci/train-delete-on-close

## docs/piano-sviluppo.md: Stato

| — | `ci/train-delete-on-close` | — | Unito (livello standard: tocca la CI): `delete-closed-train.yml` ha anche un giro ogni 6 ore (e un avvio manuale) che cancella i branch `ci/train-N` le cui pull request sono tutte chiuse. Alla chiusura del treno 45 (#365) GitHub non aveva avviato nessun run e il branch era rimasto. |
