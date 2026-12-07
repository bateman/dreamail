# fix/undo-send-shows-reply

## docs/piano-sviluppo.md: Stato

| — | `fix/undo-send-shows-reply` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): come Gmail, una risposta compare nella sua conversazione appena si preme Invia, durante la finestra di Undo send (pannello di lettura e riga dell'elenco: anteprima, data, "me" tra i mittenti), invece che allo scadere dei 10 s. È una riga locale del messaggio (`SentEcho`, id Gmail `dreamail-echo-…`) con lo stesso HTML che verrà inviato. Undo, un invio rifiutato, senza rete (Outbox) o da riprovare la tolgono: la conversazione torna com'era e la bozza si riapre come prima. A invio riuscito la riga viene sostituita, in una sola transazione e prima della sincronizzazione, dal messaggio che Gmail ha salvato (id restituito da `messages.send`), quindi nessun doppione; se la lettura fallisce la riga si toglie e la porta la sincronizzazione. Righe rimaste da un'uscita o un arresto durante la finestra si tolgono all'avvio. Esclusi: messaggi nuovi e inoltri (Gmail apre una conversazione nuova), conversazioni di un'altra casella, messaggi OpenPGP (il testo in chiaro non si salva mai). Test unitari `SentEchoTests` (mostrata, tolta con Undo o errore, nessun doppione, pulizia all'avvio, quali conversazioni). Prove manuali: C-247. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-247** Risposta visibile durante Undo send (branch `fix/undo-send-shows-reply`), con un account vero: apri una conversazione, rispondi e premi Invia: la risposta compare subito in fondo alla conversazione e la riga dell'elenco mostra subito anteprima, ora e "me", mentre il riquadro dice "Sending…". Premi Undo: la risposta sparisce, la riga torna com'era e la bozza si riapre con il testo. Invia di nuovo e attendi i 10 s e la sincronizzazione: la risposta resta, una sola volta, anche dopo aver riaperto la conversazione. Rispondi senza rete (Wi-Fi spento): allo scadere della finestra la risposta sparisce dalla conversazione e va in Outbox. Inoltro e messaggio nuovo: nessun cambiamento rispetto a prima.

## CHANGELOG.md: Unreleased

- **A reply shows in its conversation as soon as you press Send.** As in
  Gmail, the reading pane and the list row (snippet, time, "me") show it
  during the Undo send window instead of after it. Undo takes it out and
  reopens the draft as before; a send that fails or waits for the network
  takes it out too. Once Gmail has the message it replaces the local copy,
  so it never shows twice.
