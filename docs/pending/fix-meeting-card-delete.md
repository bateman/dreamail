# fix/meeting-card-delete

## docs/piano-sviluppo.md: Stato

| — | `fix/meeting-card-delete` | — | Unito (livello standard): `ComposeHelpMeScheduleUITests` non dipende più dallo schermo dell'host. Sullo schermo da 1024 pt di alcuni runner CI la finestra restava sotto la soglia dei tre pannelli (1080 pt): layout compatto, la conversazione al posto dell'elenco, e il controllo "and never the conversation" non trovava la riga (run 48492761008). La conversazione non veniva cestinata: Canc sulla scheda selezionata è consumato dal suo monitor, e il monitor della casella lascia passare Canc mentre la composizione è aperta (e Canc non è assegnabile come scorciatoia). Il test fissa finestra a 1024 pt e soglia a 900 pt, come gli altri test Calendar, e controlla anche che la conversazione resti aperta. Nessun cambiamento nell'app. |
