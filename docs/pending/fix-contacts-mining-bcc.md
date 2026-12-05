# fix/contacts-mining-bcc

## docs/piano-sviluppo.md: Stato

| — | `fix/contacts-mining-bcc` | — | Unito (livello basso rischio; review ponytail full): K1 del piano `docs/plans/2026-12-05-parked-work-analysis.md`. Il completamento degli indirizzi legge anche l'intestazione Bcc della posta inviata (etichetta `SENT`), con lo stesso peso di A e Cc (+5): chi riceve solo in copia nascosta ora compare nei suggerimenti, come in Gmail. La Bcc della posta ricevuta non esiste e non si legge. Il limite di 2000 contatti e le finestre di sincronizzazione restano; i contatti salvati e "Altri contatti" di Google sono in K2 (People API). Test unitari su Bcc, peso, posta non inviata e cestino; test UI con la posta demo (destinatario solo in Bcc). Prova manuale: C-216. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-216** Suggerimenti da Bcc (branch `fix/contacts-mining-bcc`): invia un messaggio con un destinatario solo in Bcc; al riavvio, scrivendo l'inizio del suo indirizzo o nome nel campo A di un nuovo messaggio compare tra i suggerimenti; un indirizzo che compare solo in Bcc di un messaggio ricevuto da altri non c'è mai (non esiste).

## CHANGELOG.md: Unreleased

- **Address suggestions include Bcc recipients.** People you only blind-copied
  on mail you sent now show up when you type in To, Cc or Bcc, as in Gmail.

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.82** | Nessuna nuova decisione: suggerimenti indirizzi anche da Bcc della posta inviata (K1). |
