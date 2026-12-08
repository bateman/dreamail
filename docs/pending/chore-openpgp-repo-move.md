# chore/openpgp-repo-move

## docs/piano-sviluppo.md: Stato

| — | `chore/openpgp-repo-move` | — | Unito (livello standard): la libreria OpenPGP si è spostata da `bateman/dreamail-openpgp` a `dreamail-app/dreamail-openpgp`. Aggiornati l'URL del pacchetto in `project.yml` (stessa revisione `a74682b`, tag `v0.3.2` presente nel nuovo repository, identità SwiftPM `dreamail-openpgp` invariata), `UPSTREAM` di `integrate-openpgp.py`, `--repo` e `--cert-identity` della verifica dell'attestazione nel workflow di integrazione e `docs/DEPENDENCIES.md`. La verifica accetta solo la nuova identità: si integrano solo release più nuove del pin, firmate dal workflow del nuovo repository. Il `Package.swift` della revisione fissata scarica ancora lo zip dal vecchio URL, che GitHub reindirizza; il checksum resta verificato da SwiftPM. |

## CHANGELOG.md: Unreleased

- **OpenPGP library moved.** The `dreamail-openpgp` package now comes from
  `github.com/dreamail-app/dreamail-openpgp`, at the same commit (`v0.3.2`);
  the integration workflow verifies new releases against that repository's
  signing identity.
