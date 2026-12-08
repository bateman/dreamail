# chore/openpgp-repo-move

## docs/piano-sviluppo.md: Stato

| — | `chore/openpgp-repo-move` | — | Unito (livello standard): la libreria OpenPGP si è spostata da `bateman/dreamail-openpgp` a `dreamail-app/dreamail-openpgp`. Il `main` del nuovo repository è stato riscritto: il pin passa da `a74682b` (non più su alcun ramo) a `e008a08`, stesso albero (`8015575a`) e stesso contenuto di `v0.3.2`. Aggiornati l'URL e la revisione del pacchetto in `project.yml` (identità SwiftPM `dreamail-openpgp` invariata), `UPSTREAM` di `integrate-openpgp.py`, `--repo` e `--cert-identity` della verifica dell'attestazione nel workflow di integrazione e `docs/DEPENDENCIES.md`. La verifica accetta solo la nuova identità: si integrano solo release più nuove del pin, firmate dal workflow del nuovo repository. Il `Package.swift` della revisione fissata scarica ancora lo zip dal vecchio URL, che GitHub reindirizza; il checksum resta verificato da SwiftPM. |

## CHANGELOG.md: Unreleased

- **OpenPGP library moved.** The `dreamail-openpgp` package now comes from
  `github.com/dreamail-app/dreamail-openpgp`, pinned at `e008a08`: that
  repository's rewritten `main` holds the same tree and content as the old
  pin (`v0.3.2`). The integration workflow verifies new releases against
  that repository's signing identity.
