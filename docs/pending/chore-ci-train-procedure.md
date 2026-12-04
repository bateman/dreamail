# chore/ci-train-procedure

## docs/piano-sviluppo.md: Stato

| — | `chore/ci-train-procedure` | — | Unito (livello standard): procedura del "treno" in `CLAUDE.md` (le sessioni fanno push del ramo senza aprire la PR; più rami revisionati in un solo giro di CI su `ci/train-N`, PR draft mai unita; a treno verde l'orchestratore apre le PR alle head incluse, ne annulla la CI e le unisce in squash nell'ordine del treno); il job "Shared docs" accetta tutti i frammenti su un ramo `ci/train-N` e continua a rifiutare le modifiche ai documenti condivisi. Le run di CI dei push su `main` si annullano a vicenda (gruppo `push:main`) e il job "Changed files" confronta con l'ultimo commit la cui run di push su `main` è passata, non più con il commit precedente: dopo un treno resta solo la run dell'ultimo merge, che li giudica tutti. |
