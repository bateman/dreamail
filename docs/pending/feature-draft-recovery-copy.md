# feature/draft-recovery-copy

## docs/piano-sviluppo.md: Stato

| — | `feature/draft-recovery-copy` | — | Unito (livello standard: archiviazione, cancellazione): copia di recupero della bozza in composizione (DEC-157, idea da Postie bb09ec2, `DraftSession.swift`, `DraftRecoveryStore.swift`). Prima di ogni salvataggio verso Gmail il testo della scheda va in una tabella propria del database cifrato (`draftRecoveryCopy`, migrazione v98), non nella Posta in uscita: mai mostrata, mai caricata. Gmail conferma, la Posta in uscita prende il testo o la scheda si chiude (salvata, inviata, programmata, scartata): la copia va via, con scrub del log. Un salvataggio automatico rifiutato (nuova autorizzazione, 429, 5xx) la lascia; dopo un crash o un'uscita forzata, all'avvio passa nella Posta in uscita se più recente della bozza Gmail che sostituisce (o se non ce n'è), e da lì il caricamento esistente la porta su Gmail. Solo il percorso Gmail: con Encrypt attivo non si scrive nulla e attivarlo cancella la copia. Va via con l'account. Nessun cambiamento visibile. Test unitari. Prove manuali: C-233. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-233** Copia di recupero della bozza (branch `feature/draft-recovery-copy`, DEC-157), con un account di prova: scrivere una nuova bozza (destinatario, oggetto, qualche riga) e attendere "Draft saved"; poi in https://myaccount.google.com/permissions rimuovere l'accesso di DreaMail, aggiungere una riga e attendere il salvataggio automatico: la scheda mostra "Draft not saved" e la Posta in uscita è vuota; uscire forzatamente (Opzione-Comando-Esc, Uscita forzata) e riaprire: la Posta in uscita contiene la bozza con l'ultima riga; Impostazioni → Account → Reconnect: la bozza sale su Gmail una volta sola (Bozze di Gmail web ne mostra una, con l'ultima riga, al posto della precedente) e lascia la Posta in uscita. Ripetere con Encrypt attivo (OpenPGP): nessuna bozza compare nella Posta in uscita dopo il riavvio, la bozza resta solo su questo Mac.

## CHANGELOG.md: Unreleased

- **Unsaved draft text survives a crash.** While you write, the text is
  kept in the encrypted database until Gmail confirms the save. If Gmail
  refuses an automatic save (sign-in to renew, rate limit, server error)
  and DreaMail then crashes or is force quit, the draft is in the Outbox
  at the next launch and uploads to Gmail from there. Encrypted drafts are
  unchanged: they stay on this Mac.

## docs/registro-decisioni.md: Decisioni

| DEC-157 | **Copia di recupero della bozza in composizione: tabella propria, solo percorso Gmail** | Idea da Postie (bb09ec2, `Postie/Models/DraftSession.swift`, `Postie/Gmail/DraftRecoveryStore.swift`), adattata. Un salvataggio automatico rifiutato da Gmail per motivi diversi dalla rete (nuova autorizzazione, 429, 5xx, intestazione rifiutata) lasciava il testo solo nella scheda (`DraftSavePolicy`): un crash lo perdeva. Ora, prima di ogni salvataggio verso Gmail, la scheda scrive e attende una copia (`draftRecoveryCopy`, v98, nel database cifrato: account, id della bozza Gmail sostituita, contenuto come riga della Posta in uscita, data), una riga per scheda. Non nella tabella `localDraft`: quella è la Posta in uscita, mostrata e caricata da `flushLocalDrafts`, e ogni copia diventerebbe una bozza in più su Gmail. La copia va via appena Gmail ha creato la bozza (prima del resto del salvataggio, così un crash dopo non la carica una seconda volta), quando la Posta in uscita prende il testo (nella stessa transazione), e alla chiusura della scheda (salvata, inviata, programmata o scartata); ogni scrittura e cancellazione è seguita dallo scrub del log (DEC-019). All'avvio, prima che la Posta in uscita sia letta o caricata, una copia rimasta diventa una bozza della Posta in uscita se più recente della bozza Gmail in cache con lo stesso id (o se non ce n'è), aggiornando la riga della Posta in uscita da cui la scheda era stata aperta invece di raddoppiarla; poi tutte le copie vanno via. Solo percorso Gmail: con Encrypt attivo la bozza è già solo su questo Mac (DEC-097) e non si scrive alcuna copia; attivare Encrypt cancella la copia con quella della Posta in uscita. Le bozze solo firmate seguono il percorso normale. Senza rete la bozza va direttamente nella Posta in uscita, senza copia. Cascata con l'account e cancellazione esplicita alla sua rimozione. Nessun cambiamento visibile. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.98** | Aggiunta DEC-157 (copia di recupero della bozza in composizione: tabella propria, solo percorso Gmail). |
