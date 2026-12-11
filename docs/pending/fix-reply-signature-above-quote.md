# fix/reply-signature-above-quote

## docs/piano-sviluppo.md: Stato

| — | `fix/reply-signature-above-quote` | — | Livello standard: una risposta riaperta (bozza, invio annullato, programmato, Posta in uscita) apre con la citazione chiusa dietro "…", come Gmail; la firma Gmail resa, disegnata sotto l'editor, finiva sotto la citazione. `ComposeQuote.collapsed` divide il corpo in testa e citazione byte per byte (testo e HTML inviati invariati); usata anche dal pulsante "…" di chiusura. Resta: con la citazione aperta a mano, la firma resa compare ancora sotto la citazione. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-295** Firma sopra la citazione in una risposta riaperta (branch `fix/reply-signature-above-quote`): con una firma Gmail resa come predefinita per le risposte, rispondere a un proprio messaggio che cita a sua volta un altro (citazione annidata con la firma precedente), chiudere la finestra e riaprire la bozza (o Annulla dopo Invia): l'editor mostra solo il testo, poi la firma, poi "…"; la citazione è chiusa.
- ☐ **C-296** Stessa risposta inviata (branch `fix/reply-signature-above-quote`): in Gmail web il messaggio ricevuto ha la firma subito dopo il testo e sopra "On … wrote:", la citazione nascosta dietro "…"; il testo semplice ha la firma prima della riga "On … wrote:".

## CHANGELOG.md: Unreleased

- **Reply signature above the quote.** A reply opened again (a draft,
  an undone or scheduled send) starts with the quoted message collapsed
  behind "…", as in Gmail, so its signature shows above the quote instead
  of below it.
