# tooling/precheck-fail-fast

## docs/piano-sviluppo.md: Stato

| — | `tooling/precheck-fail-fast` | — | Unito (livello standard): `make precheck` (`scripts/precheck.py`, solo libreria standard, pochi secondi su Linux), da lanciare prima di ogni push. Segnala con file:riga i tipi e le funzioni usati da un file di test ma dichiarati solo in sorgenti che il target di test non compila (da `project.yml`), e replica sette regole che i test unitari verificano leggendo i sorgenti (OpenPGP solo dai file elencati, cache Chat e Calendar, switch del Calendar, server MCP, nessuna chiave privata), leggendo pattern ed elenchi dai test stessi: se un test cambia forma la regola fallisce invece di passare in silenzio. Lancia anche `make docs-check`, `check-workflows.py` e `check-shared-docs.py`. Gira anche nel job "Shared docs". In CI, se "Unit tests & build" fallisce, il job "Stop the run after a unit failure" annulla la run (token con `actions: write` in un job che non fa checkout) invece di lasciar girare i job UI per ~25 minuti; "CI result" resta rosso. `CLAUDE.md` aggiornato: `make precheck` prima di ogni push, arresto della run dopo un errore dei test unitari, e nuova sezione sull'orchestratore locale sul Mac del proprietario (passaggio di consegne tramite file, un solo orchestratore alla volta, verifiche locali complete prima del push, solo inbox demo). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-210** Arresto rapido della CI (branch `tooling/precheck-fail-fast`): in una pull request con un errore di compilazione o un test unitario rosso, il job "Stop the run after a unit failure" parte appena fallisce "Unit tests & build", i job UI risultano annullati entro un minuto, e "CI result" è rosso; in una run verde quel job risulta saltato e i job UI partono insieme ai test unitari come prima.

## CHANGELOG.md: Unreleased

- **CI: a pre-push check and a run that stops at the first build failure.**
  `make precheck` (`scripts/precheck.py`) finds on Linux, in seconds, a
  unit test that uses a type its target does not compile, and the source
  rules that unit tests enforce by reading the sources, with the patterns
  read from the tests themselves; it also runs the docs, workflow and
  shared-docs checks. CI runs it too. When "Unit tests & build" fails, CI
  cancels the rest of the run instead of running the UI jobs for another
  25 minutes; "CI result" stays red.
