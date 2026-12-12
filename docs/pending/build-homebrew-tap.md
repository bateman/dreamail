# build/homebrew-tap

## docs/piano-sviluppo.md: Prove

- ☐ **C-348** Installazione con Homebrew (branch `build/homebrew-tap`, DEC-212): dopo la prima release con il DMG e il push del tap, su un Mac o un utente senza DreaMail `brew install --cask dreamail-app/tap/dreamail` scarica il DMG della release, ne verifica lo sha256 e mette DreaMail.app in Applications; `brew info --cask dreamail` mostra la versione della release, macOS >= 27 e arm64.
- ☐ **C-349** Primo avvio e aggiornamento dopo Homebrew (branch `build/homebrew-tap`): l'app installata con brew si apre dopo "Open Anyway" in Privacy & Security, come dice il caveat; alla release successiva si aggiorna da sola con "Update app", e `brew upgrade` non la tocca (`auto_updates`).
- ☐ **C-350** Disinstallazione con zap (branch `build/homebrew-tap`): `brew uninstall --zap --cask dreamail` toglie l'app, `~/Library/Containers/io.github.bateman.DreaMail`, `~/Library/Application Scripts/io.github.bateman.DreaMail` e `~/Library/Logs/DreaMailRelauncher.log`; una nuova installazione riparte dalla configurazione iniziale.

## CHANGELOG.md: Unreleased

- **Install with Homebrew.** `brew install --cask dreamail-app/tap/dreamail`
  installs DreaMail from the release DMG. DreaMail still updates itself;
  `brew uninstall --zap --cask dreamail` also removes its data. The app is
  not notarized yet, so the first launch still needs Open Anyway in
  Privacy & Security.

## docs/registro-decisioni.md: Decisioni

| DEC-212 | **Tap Homebrew prima della notarizzazione, solo il nostro tap, nessun push da make** | Il cask `dreamail` vive nel tap del progetto, `dreamail-app/homebrew-tap`, non in homebrew/cask: lì un'app non notarizzata non entra. Scarica il DMG della release (DEC-211), con `auto_updates true` perché l'app si aggiorna da sola, `depends_on arch: :arm64` e macOS 27; `zap` toglie solo i percorsi che l'app scrive davvero (il container sandbox, Application Scripts, il log del relauncher); un caveat spiega "Open Anyway". `make release` finisce con `make tap-bump`, che prende versione e sha256 del DMG dal `SHA256SUMS` della release pubblicata, salta bozze e pre-release, e fa il commit nel clone locale `build/homebrew-tap` con autore `bateman@users.noreply.github.com` e senza trailer di sessione; non fa mai push e stampa il comando, così la pubblicazione nel tap resta un passo visibile e separato. Con #406 (Developer ID) si toglie il caveat. | Un'installazione con un comando subito, senza aspettare l'Apple Developer Program; un push automatico in un repository pubblico da `make` sarebbe un effetto difficile da annullare. |

## docs/registro-decisioni.md: Versioni

| 2026-12-12 | **1.33** | Aggiunta DEC-212: tap Homebrew prima della notarizzazione, solo il nostro tap, nessun push da make. |
