# feat/diagnostics-report

## docs/piano-sviluppo.md: Stato

| — | `feat/diagnostics-report` | — | Unito (livello standard): Impostazioni → Diagnostics mostra un rapporto redatto (versione, macOS, funzioni attive, per account solo l'etichetta hash con stato di sync, ultimo errore per tipo e codice, code in attesa e perché, messaggi mancanti, coda del log diagnostico) con Copy, Save… e Send…; nulla parte da solo (#403). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-318** Diagnostics (branch `feat/diagnostics-report`, #403): Impostazioni → Diagnostics con due account demo; il rapporto non contiene indirizzi, nomi, oggetti, nomi di etichette né il nome utente nei percorsi; ogni account compare come `acct-…`; Refresh lo ricostruisce.
- ☐ **C-319** Diagnostics, uscite: Copy mette il testo negli appunti; Save… scrive un file .txt identico al testo mostrato; Send… apre una nuova mail senza destinatario con oggetto "DreaMail diagnostics report" e il rapporto nel corpo, e porta in primo piano la finestra della posta.
- ☐ **C-320** Diagnostics offline: con la rete spenta e una modifica fatta (archivia), il rapporto dice "Network: offline" e, per l'account, "queued edits=1 … (why: offline …)".

## CHANGELOG.md: Unreleased

- **Diagnostics report.** Settings → Diagnostics shows a redacted report:
  app version, macOS, enabled features, and per account (as an anonymous
  tag, never the address) the sync state, last error, what is waiting and
  why, plus the tail of the diagnostic log. Copy it, save it as a text
  file, or send it in a new message you address yourself; nothing is sent
  automatically.
