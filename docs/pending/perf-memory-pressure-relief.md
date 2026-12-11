# perf/memory-pressure-relief

## docs/piano-sviluppo.md: Stato

| — | `perf/memory-pressure-relief` | — | Unito (livello basso rischio): dopo un picco (un blocco di sincronizzazione, una conversazione chiusa) e 2 s di quiete, la memoria libera torna al sistema con `malloc_zone_pressure_relief`; non nei primi 10 s dall'avvio, non più di una volta ogni 30 s (#404, chiusa senza misura: il demo inbox non ha picchi). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-331** Su una casella grande (branch `perf/memory-pressure-relief`): apri alcune conversazioni lunghe con molte immagini e annota la memoria di DreaMail in Monitoraggio Attività; chiudile e attendi qualche secondo: la memoria scende rispetto al picco invece di restarvi.
- ☐ **C-332** Durante una sincronizzazione lunga (branch `perf/memory-pressure-relief`): l'app resta fluida, senza scatti ogni pochi secondi.

## CHANGELOG.md: Unreleased

- **Memory goes back after peaks.** Once DreaMail is quiet again after a big sync or a long conversation, it returns freed memory to macOS, so Activity Monitor no longer keeps showing the peak.
