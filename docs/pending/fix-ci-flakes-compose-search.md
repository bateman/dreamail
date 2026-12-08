# fix/ci-flakes-compose-search

## docs/piano-sviluppo.md: Stato

| — | `fix/ci-flakes-compose-search` | — | Unito (livello standard: tocca la CI): due UI test instabili. (1) `ComposeFooterUITests.testAReopenedDraftIsTheFloatingCardWithItsSignatureOnce` bloccato nel train 41 (run 48050781205): lo spindump di XCTest mostra WindowServer fermo nel driver GPU paravirtuale (`deleteMemorylessTexture` ↔ `deleteHostResourceID`, thread principale fermo da 168 s), l'app e il runner in attesa di WindowServer; nessun blocco nell'app. Lo stesso stallo ha colpito altri test (run 47894905436, 47952299265, 48075120540). Iniziando a metà test, dava "exceeded execution time allowance" e non "does not have a process ID", quindi `ui-watchdog.sh` non partiva e il job arrivava al timeout di 32 minuti: ora parte anche su un timeout di test. (2) `SearchSuggestionsAccountScopeUITests.testSuggestionsFollowTheAccountInView` (train 40, run 48045283454): l'Esc prima del cambio account ha impiegato 5,1 s a essere sintetizzato e non è arrivato all'app; il campo è rimasto attivo e il `/` successivo è stato scritto nel campo ("priya/priya"). Il test seleziona ora il testo del campo (⌘A) prima di scrivere la ricerca. |

## CHANGELOG.md: Unreleased

- **CI: the WindowServer watchdog also starts on a test timeout.** The
  runner's paravirtual-GPU deadlock can begin mid-test: the test then
  "exceeded execution time allowance" and the job ran into its 32-minute
  limit, since the watchdog waited for "does not have a process ID". It
  now checks after a test timeout too.
