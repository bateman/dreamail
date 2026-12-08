# fix/create-event-guests

## docs/piano-sviluppo.md: Stato

| — | `fix/create-event-guests` | — | Unito (livello a basso rischio): «Create event» da un messaggio precompila gli invitati solo se il mittente è l'utente (un suo indirizzo o alias): allora i destinatari (A e Cc), altrimenti nessuno (DEC-169, diverso da Gmail, che aggiunge tutti i partecipanti). Nell'editor degli eventi (pannello e vista grande) un pulsante X «Remove all guests» accanto agli invitati, visibile quando ce ne sono. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-258** «Create event» e invitati (branch `fix/create-event-guests`, DEC-169): (1) da un messaggio ricevuto da un'altra persona, «Create event» apre l'editor senza invitati; (2) da un messaggio inviato da te (o da un tuo alias), gli invitati sono i destinatari A e Cc, mai Ccn, senza i tuoi indirizzi; (3) con almeno un invitato compare una piccola X accanto all'elenco: il suggerimento dice «Remove all guests», VoiceOver legge lo stesso; un clic toglie tutti gli invitati e la X sparisce; (4) lo stesso nell'editor nel pannello e in quello grande; senza invitati la X non c'è.

## CHANGELOG.md: Unreleased

- **Create event adds guests only to your own messages.** From a message
  you sent (from the account or one of its aliases), the guests are its To
  and Cc recipients; from a message you received there are none. The event
  editor has a small X, "Remove all guests", next to the guest list.

## docs/registro-decisioni.md: Decisioni

| DEC-169 | **«Create event» da un messaggio: invitati solo se il mittente è l'utente** | Su richiesta del proprietario, in modo diverso da Gmail (che aggiunge tutti i partecipanti). Un messaggio il cui Da è un indirizzo dell'utente (account o alias «send-as») dà come invitati A e Cc, senza gli indirizzi dell'utente e mai Ccn; un messaggio ricevuto da altri non dà invitati. Nell'editor degli eventi un pulsante X «Remove all guests» toglie tutti gli invitati. |

## docs/registro-decisioni.md: Versioni

| 2026-12-08 | **1.12** | Aggiunta DEC-169: invitati di «Create event» solo se il mittente è l'utente. |
