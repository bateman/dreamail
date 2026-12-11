# perf/bench-memory-startup

## docs/piano-sviluppo.md: Stato

| — | `perf/bench-memory-startup` | — | Unito (livello basso rischio): `make bench-startup` e `make bench-memory` misurano avvio (a freddo e a caldo, fino alla prima riga della posta) e memoria a riposo sul demo inbox; metodo e risultati in `docs/performance.md` (#383). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-329** `make bench-startup` (branch `perf/bench-memory-startup`): finisce con le mediane a freddo e a caldo, nell'ordine di 1 s sul demo inbox.
- ☐ **C-330** `make bench-memory` (branch `perf/bench-memory-startup`): finisce con la mediana del footprint a riposo, nell'ordine di 100 MB.
