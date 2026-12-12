# build/release-dmg

## docs/piano-sviluppo.md: Prove

- ☐ **C-346** DMG nella release (branch `build/release-dmg`, DEC-211): la prossima release ha `DreaMail-<versione>.dmg` accanto allo zip, e `SHA256SUMS` elenca entrambi con la somma giusta (`shasum -a 256 -c SHA256SUMS` nella cartella dei due file scaricati).
- ☐ **C-347** Installazione dal DMG (branch `build/release-dmg`): aperto il DMG, la finestra "DreaMail" mostra DreaMail e il collegamento Applications; trascinato DreaMail su Applications ed espulso il DMG, l'app si apre dopo "Open Anyway" in Privacy & Security; un'installazione esistente si aggiorna ancora dallo zip con "Update app".

## CHANGELOG.md: Unreleased

- **Install from a DMG.** Each release now also has `DreaMail-<version>.dmg`:
  open it and drag DreaMail onto Applications. The zip is still there, and
  updates keep using it. The DMG is not notarized yet, so the first launch
  still needs Open Anyway in Privacy & Security.

## docs/registro-decisioni.md: Decisioni

| DEC-211 | **DMG di installazione non firmato ora, firmato e notarizzato con #406** | `make release` pubblica anche `DreaMail-<versione>.dmg` (immagine compressa in sola lettura, volume "DreaMail", DreaMail.app e un collegamento ad Applications, senza sfondo né disposizione della finestra), fatto con `hdiutil` dalla stessa app verificata dello zip, ed elencato in `SHA256SUMS`. Il DMG non è firmato né notarizzato: senza Developer ID non si può; l'app dentro ha la firma di oggi. Lo zip resta com'è perché l'aggiornamento nell'app scarica solo quello. Con #406 (Developer ID) il DMG sarà firmato e notarizzato; il tap Homebrew resta in #407. | Un installer familiare subito, senza aspettare l'Apple Developer Program; Gatekeeper chiede "Open Anyway" come per lo zip. |

## docs/registro-decisioni.md: Versioni

| 2026-12-12 | **1.32** | Aggiunta DEC-211: DMG di installazione non firmato ora, firmato e notarizzato con #406. |
