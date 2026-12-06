# feature/fork-release-channel

## docs/piano-sviluppo.md: Stato

| — | `feature/fork-release-channel` | — | Unito (livello standard: updater e build): canale di rilascio del fork `bateman/dreamail`, impostato solo in `Config/Local.xcconfig` del proprietario (DEC-160). La build Debug non cerca mai aggiornamenti (`project.yml` svuota il canale per Debug); `make release` rifiuta se il canale dell'app compilata non è il repository su cui pubblica `gh`; l'app rifiuta una release senza `SHA256SUMS` (al massimo 64 KB), un download oltre 200 MB (contati i byte ricevuti) e uno zip con più di 20.000 voci o più di 1 GB espanso, controllato sulla directory dello zip con `zipinfo -t` e poi su ciò che `ditto` scrive davvero, che viene fermato oltre i limiti (F-08: limiti di byte e voci; scadenza e riserva di disco ancora aperte). I download parziali rimasti da un crash vengono rimossi come le cartelle di lavoro. `make release` rifiuta un certificato di firma il cui nome contiene un indirizzo e-mail, salvo `ACCEPT_SIGNER_ADDRESS=1`; `make install` mostra il canale dell'app compilata. `make install` e `make release` accendono AI (con server MCP), OpenPGP, Calendar e Chat e lo controllano nell'app compilata. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-235** Aggiornamento in-app dal canale del fork (branch `feature/fork-release-channel`, DEC-160): con `DREAMAIL_UPDATE_CHANNEL = bateman/dreamail` in `Config/Local.xcconfig`, installare la 0.8.0 con `make install`; pubblicare la 0.8.1 con `make release ACCEPT_SIGNER_ADDRESS=1`; nell'app installata Impostazioni → Aggiornamenti → Controlla: compare la 0.8.1, «Installa e riavvia» chiede una volta l'accesso ad Applicazioni, installa e riapre DreaMail 0.8.1 con AI, OpenPGP, Calendar e Chat presenti e nessun provider AI configurato in partenza. In «DreaMail Debug» (`make run`) Impostazioni → Aggiornamenti dice che la build non ha canale e non offre aggiornamenti.

## CHANGELOG.md: Unreleased

- **The installed app updates itself from this fork's releases.** Release
  builds made with `DREAMAIL_UPDATE_CHANNEL = bateman/dreamail` in
  `Config/Local.xcconfig` check `bateman/dreamail` once a day; the Debug
  build never does. The updater now refuses a release without `SHA256SUMS`,
  a download over 200 MB and an archive with over 20,000 entries or over
  1 GB unpacked: checked on the zip's directory, then on what extraction
  actually writes, which is stopped past either limit. `make release`
  refuses an app whose update channel is not the repository it publishes
  to, and a signing certificate named with an e-mail address unless
  `ACCEPT_SIGNER_ADDRESS=1` is passed. Installed and
  released builds now include the AI features, OpenPGP, Google Calendar and
  Google Chat; no AI provider or key is built in.

## docs/registro-decisioni.md: Decisioni

| DEC-160 | **Canale di rilascio del fork: `bateman/dreamail` (precisa DEC-009 e DEC-011)** | Le condizioni di DEC-009 sono soddisfatte. **Canale:** `bateman/dreamail`, impostato solo in `Config/Local.xcconfig` del proprietario (`DREAMAIL_UPDATE_CHANNEL = bateman/dreamail`), mai in un file tracciato: un clone, la CI e le build ad-hoc restano senza canale. **Publisher:** il Team ID dell'app in esecuzione (Personal Team del proprietario, firma Apple Development); la notarizzazione resta obbligatoria solo per Developer ID. **Anti-rollback:** quello esistente, tag più recente e versione del bundle uguale al tag. **F-08, chiusi i limiti di byte e voci:** download oltre 200 MB rifiutato contando i byte ricevuti (anche senza Content-Length), `SHA256SUMS` obbligatorio e al massimo 64 KB; estrazione limitata a 20.000 voci e 1 GB, controllati prima con `zipinfo -t` sulla directory dello zip (che può mentire) e poi su ciò che `ditto` scrive davvero, misurato ogni 50 ms e alla fine, con `ditto` fermato oltre i limiti (il superamento tra due misure dipende dalla velocità del disco); download parziali vecchi rimossi con le cartelle di lavoro; `scripts/update-dreamail.sh` usa gli stessi limiti di download (`curl --max-filesize`). **Restano aperti** di F-08: una scadenza propria (valgono solo i timeout di URLSession) e la riserva di spazio su disco. **Nome del firmatario:** il nome del certificato Apple Development contiene l'indirizzo dell'Apple ID del proprietario ed è incluso in ogni zip pubblico; il proprietario lo accetta esplicitamente. `make release` rifiuta un certificato il cui nome contiene un indirizzo e-mail salvo `ACCEPT_SIGNER_ADDRESS=1`, senza mai stampare il nome. **Debug inerte:** `project.yml` imposta `DREAMAIL_UPDATE_CHANNEL: ""` per la configurazione Debug, e un'impostazione del target prevale sullo xcconfig; solo Release legge il canale da `Local.xcconfig`. `make release` rifiuta se `DreaMailUpdateChannel` dell'app compilata differisce da `gh repo view`. **Contenuto della release stabile:** `make install` e `make release` accendono AI e server MCP, OpenPGP, Calendar e Chat (`DREAMAIL_AI_FEATURES`, `DREAMAIL_PGP`, `DREAMAIL_CALENDAR`, `DREAMAIL_CHAT` = YES sulla riga di comando, verificati nell'app compilata). Per la release del fork del proprietario questo precisa DEC-011: lo zip è pubblico su GitHub, ma nella build non c'è alcuna chiave né configurazione di provider AI (Info.plist porta solo l'interruttore; provider, chiavi ed endpoint li imposta l'utente a runtime, le chiavi nel Portachiavi). Lo xcconfig tracciato li lascia tutti spenti per Debug, CI e cloni. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **1.01** | Aggiunta DEC-160 (canale di rilascio `bateman/dreamail` solo in `Local.xcconfig`, Debug inerte, F-08 chiuso con limiti di download ed estrazione, `SHA256SUMS` obbligatorio, nome del firmatario accettato con `ACCEPT_SIGNER_ADDRESS=1`, release stabile con AI, OpenPGP, Calendar e Chat; precisa DEC-009 e DEC-011). |
