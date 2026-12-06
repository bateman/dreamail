# feature/about-build-number

## docs/piano-sviluppo.md: Stato

| — | `feature/about-build-number` | — | Unito (livello standard: build e rilascio): il pannello Informazioni mostra l'identità della build, «Version 0.7.0 (build 1489 · e4310306, 6 Dec 2026)»: numero di build = numero di commit di HEAD (`CFBundleVersion`), più hash breve e data del commit, passati dal Makefile a ogni build prima della firma (DEC-159). `MARKETING_VERSION` resta la versione di rilascio, l'unica confrontata dall'aggiornamento in-app. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-234** Identità della build in Informazioni (branch `feature/about-build-number`, DEC-159): dopo `make install` (o `make run DEMO=1`) aprire DreaMail → About DreaMail; la riga della versione mostra «(build N · hash, data)» con hash e data dell'ultimo commit (`git log -1`). Fare un nuovo commit, ricostruire e riaprire: il numero di build sale e hash e data cambiano. La versione prima delle parentesi resta `MARKETING_VERSION`.

## CHANGELOG.md: Unreleased

- **About shows which build you run.** The version line now reads e.g.
  "Version 0.7.0 (build 1489 · e4310306, 6 Dec 2026)": the build number is
  the commit count, followed by the commit and its date, set at every
  build. The release version and in-app updates are unchanged.

## docs/registro-decisioni.md: Decisioni

| DEC-159 | **Identità della build: numero di commit, hash e data, dal Makefile** | Il numero di build (`CFBundleVersion`) è `git rev-list --count HEAD`; hash breve e data del commit (Unix time) vanno in Info.plist come `DreaMailCommit` e `DreaMailCommitDate`. Il Makefile li passa a `xcodebuild` in `build`, `install` e `release` come impostazioni proprie (`DREAMAIL_BUILD_NUMBER`, `DREAMAIL_COMMIT`, `DREAMAIL_COMMIT_DATE`), quindi entrano nel plist prima della firma e non toccano gli altri target né la cache di compilazione (una nuova build ricalcola solo Info.plist e firma). Default in `Config/Signing.xcconfig`: conteggio 0 e valori vuoti; una build da Xcode o senza git mostra solo «Version 0.7.0», un clone shallow passa conteggio 0 (il conteggio sarebbe sbagliato) e mostra hash e data. `MARKETING_VERSION` non cambia significato: è la versione di rilascio e l'unica che l'aggiornamento in-app, `make release` e `update-dreamail.sh` leggono (`CFBundleShortVersionString`); nessuno legge `CFBundleVersion`. Alternative scartate: una fase di script che riscrive Info.plist (dopo la firma la invaliderebbe) e `CURRENT_PROJECT_VERSION` diretto sulla riga di comando (vale per ogni target, pacchetti compresi). |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **1.00** | Aggiunta DEC-159 (identità della build in Informazioni: numero di commit, hash e data, dal Makefile). |
