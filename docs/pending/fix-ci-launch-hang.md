# fix/ci-launch-hang

## docs/piano-sviluppo.md: Stato

| — | `fix/ci-launch-hang` | — | Unito (livello standard): diagnosi dei job UI bloccati su "Application … does not have a process ID". In 7 job (run 47236195073, 47286689147, 47385933814, 47413770446, 47443521061, 47459825400, 47499017380) WindowServer resta fermo per sempre nel driver GPU paravirtuale mentre libera una texture (`AppleParavirtResource::deleteHostResourceID` → `IOGPUScheduler::scheduleWorkqueue`): 5 volte a 20–70 ms dall'uscita dell'app del test precedente (uscita confermata: "Not Running" e nessun suo processo negli spindump), 2 volte durante un test con l'app viva. Due casi sono su commit senza #232 (9c264cb, c704bd0) e l'immagine del runner è la stessa (20261123.0387.2) in tutte le run: non dipende dalla toolbar né dall'app, che resta invariata. Nuovo `.github/scripts/ui-watchdog.sh` nei tre job UI: al primo "no process ID" salva processi DreaMail vivi, spindump e log di WindowServer e registro della GPU (artifact `ui-test-failure-*`, cartella `WindowServer`); se lo spindump mostra il blocco, ferma xcodebuild con un errore che lo nomina, invece di arrivare al timeout dopo oltre 30 minuti. Test del rilevamento in `test_ci_checks.py`. |

## CHANGELOG.md: Unreleased

- **CI: UI jobs stop at once on the runner's WindowServer deadlock.** When
  WindowServer hangs in the paravirtual GPU driver, no app can start and
  every later UI test failed after ~70 s until the job timed out (30+
  minutes). `.github/scripts/ui-watchdog.sh` now saves WindowServer
  diagnostics at the first "does not have a process ID" and, when the dump
  shows that deadlock, stops the tests with an error that names it.
