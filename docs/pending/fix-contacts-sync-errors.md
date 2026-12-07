# fix/contacts-sync-errors

## docs/piano-sviluppo.md: Stato

| — | `fix/contacts-sync-errors` | — | Unito (livello standard: rete, log): un errore della sincronizzazione dei Contatti Google non resta più muto. Prima ogni errore che non fosse un permesso mancante o un token rifiutato (API People spenta nel progetto, errore HTTP, risposta illeggibile, rete, database) metteva in pausa l'account in silenzio: Impostazioni diceva "Connected", il pannello "No contacts" e il log unificato non aveva nulla. Ora l'ultimo errore, in parole semplici e mai con il testo del server, compare in Impostazioni → Accounts sulla riga Google Contacts e nel pannello Contatti vuoto (API People non attiva: "The People API is not enabled…"; altri errori: il messaggio breve); un permesso mancante dice "Reconnect and allow Contacts", con un pulsante nel pannello; la prima sincronizzazione mostra "Syncing contacts…". Ogni errore va in `DiagnosticLog` (`CONTACTS-SYNC-FAIL`, tag dell'account, sorgente, stato HTTP e token del motivo; nessun indirizzo, nome o corpo), anche una pagina illeggibile (percorso del campo) e una lettura della cache fallita. L'errore di una sorgente (salvati o «altri») non ferma più l'altra, salvo limiti di frequenza, permesso e accesso. Una concessione salvata senza sorgenti chiede di riconnettere. Con le pagine reali di `people.connections.list` e `otherContacts.list` su un database nuovo la sincronizzazione salva i contatti (test): richieste, `readMask` e decodifica non sono la causa. Demo: `DREAMAIL_DEMO_CONTACTS_ERROR=1` simula l'API spenta. Test unitari e UI. Prove manuali: C-241. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-241** Errori della sincronizzazione dei Contatti (branch `fix/contacts-sync-errors`), sull'app stabile del proprietario dopo l'aggiornamento: aprire il pannello Contatti; compaiono i contatti, oppure il pannello e Impostazioni → Accounts (riga Google Contacts) dicono perché. Annotare il testo mostrato e, se serve, le righe `CONTACTS-SYNC-FAIL` di `log show --predicate 'subsystem == "io.github.bateman.DreaMail.diag"' --last 1h`.

## CHANGELOG.md: Unreleased

- **Google Contacts says why it is empty.** When a contacts sync fails,
  Settings → Accounts and the empty Contacts panel now show the reason in
  plain words (for example, the People API is not enabled in the Google
  Cloud project, or Contacts access needs to be allowed again) instead of
  "Connected" and "No contacts". The panel shows "Syncing contacts…"
  during the first sync, a failure of saved contacts no longer stops
  "Other contacts", and failures go to the diagnostics log without
  addresses, names or server text.
