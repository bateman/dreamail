# chore/docs-fragments

## docs/piano-sviluppo.md: Stato

| — | `chore/docs-fragments` | — | Unito (livello standard): le PR non toccano più `CHANGELOG.md`, `docs/piano-sviluppo.md` e `docs/registro-decisioni.md`; scrivono le voci in `docs/pending/<branch>.md` (formato in `docs/pending/README.md`), che `make docs-collect` (`scripts/collect_docs.py`) consolida da un branch `docs/collect-…`. Il job Linux "Shared docs" della CI rifiuta le modifiche dirette e controlla formato e unicità di C-id, DEC e versioni. |
