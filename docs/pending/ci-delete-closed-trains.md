# ci/delete-closed-trains

## docs/piano-sviluppo.md: Stato

| — | `ci/delete-closed-trains` | — | Unito (livello standard: tocca la CI): il nuovo workflow `delete-closed-train.yml` cancella il branch `ci/train-N` quando la sua pull request si chiude. I treni non vengono mai uniti, quindi l'impostazione "Automatically delete head branches" (attivata il 9 dicembre 2026) non li tocca: ne erano rimasti 42 su GitHub. |

## CHANGELOG.md: Unreleased

- **CI: closed train branches are deleted.** A `ci/train-N` branch is
  deleted when its pull request closes; merged pull requests already lose
  their branch through the repository setting.
