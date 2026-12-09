# ci/ui-smoke-three-shards

## docs/piano-sviluppo.md: Stato

| — | `ci/ui-smoke-three-shards` | — | Unito (livello standard: tocca la CI): i test UI smoke passano da 2 a 3 shard. Con 2 shard ognuno aveva circa 24 minuti di test più circa 4 di build: lo shard 1 è arrivato al limite di 32 minuti del passo (run 48270927108 e 48166545086 su `main`, 30 minuti sulla PR #359). Il commento del workflow chiede un altro shard, non un limite più alto, quando uno shard supera regolarmente i quindici minuti. `.github/ui-test-durations.txt` ora riporta la media di due run verdi (48173818308 e 48265557097) per tutte le 60 classi, non più 45 misure di novembre: circa 16 minuti di test per shard. Nessun controllo obbligatorio cambia nome: il ruleset di `main` richiede solo "CI result". |

## CHANGELOG.md: Unreleased

- **CI: UI smoke tests run in three shards.** Each of the two shards had
  about 24 minutes of tests and one reached the step's 32-minute limit;
  three shards have about 16 minutes each. The per-class durations the
  split uses are measured again from two green runs.
