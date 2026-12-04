# fix/offline-draft-invalid-to

## docs/piano-sviluppo.md: Stato

| — | `fix/offline-draft-invalid-to` | — | Unito (bozze, rete e dati salvati; livello standard; review ponytail e audit di sicurezza): gli header From, To, Cc e Bcc passano da `AddressHeader` (voci non valide escluse, nomi tra virgolette o in RFC 2047, domini IDN in Punycode, nessun separatore vuoto, folding a 78 byte), così Gmail non rifiuta più bozze e invii con "Invalid To header" (DEC-130). La coda dell'Outbox (`OutboxUpload`) non si ferma su una bozza rifiutata e dice quale bozza e cosa fare; l'invio rifiuta prima della rete un indirizzo non valido, con il messaggio di Gmail; i chip non validi sono rossi. UI test `ComposeInvalidRecipientUITests`. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-147** Indirizzi non validi in bozze e invii (branch `fix/offline-draft-invalid-to`, DEC-130), con un account reale e solo indirizzi di prova: (1) nel compose scrivere `nobody@` nel To e una virgola: il chip è rosso; chiudere con Esc: la bozza compare in Drafts (anche su Gmail sul web) senza quell'indirizzo, e un banner dice che è stata salvata senza `nobody@`; (2) con la rete spenta, scrivere una bozza con un indirizzo valido e uno incompleto, chiuderla, riaccendere la rete: la bozza arriva in Drafts senza l'indirizzo incompleto, il banner lo nomina e l'Outbox si svuota; (3) con due bozze offline, se Gmail ne rifiuta una per un altro motivo, l'altra si carica lo stesso e il banner nomina la bozza rimasta nell'Outbox (una sola volta finché non viene modificata); (4) Invia con un chip non valido: il messaggio resta nel compose con "The address … was not recognized", nulla parte; (5) un destinatario con nome "Cognome, Nome", uno con nome accentato e uno con dominio internazionale (per esempio `…@bücher.example` su un indirizzo di prova): la bozza si salva e, su Gmail sul web, i nomi si leggono come scritti; (6) una bozza con una trentina di destinatari si salva e si invia. |

## CHANGELOG.md: Unreleased

- **Drafts with an incomplete address are saved, as in Gmail.** A
  half-typed address such as `name@` made Gmail refuse the whole draft
  ("Couldn't upload an offline draft: … Invalid To header"), and the
  draft came back to the Outbox at every reconnect. Such an entry is now
  red in compose, the draft is saved to Drafts without it and a banner
  names it; Send keeps the message in compose with Gmail's "was not
  recognized" message. Names with commas, quotes or accents and
  international domains are written so Gmail accepts them, and long
  recipient lists are folded. A draft Gmail still refuses no longer holds
  up the other Outbox drafts, and the banner says which draft it is and
  what to do instead of showing the API error.

## docs/registro-decisioni.md: Decisioni

| DEC-130 | **Indirizzi non validi: la bozza si salva senza, l'invio si ferma, come Gmail** | (1) **Header costruiti, non copiati**: From, To, Cc e Bcc passano da `AddressHeader`. Ogni voce deve essere una mailbox RFC 5322: parte locale dot-atom (o tra virgolette) di al massimo 64 byte, dominio di almeno due etichette con l'ultima non numerica; lettere non ASCII ammesse (RFC 6531/6532), il dominio esce in Punycode (`xn--`). Nomi con caratteri speciali tra virgolette con escape, nomi non ASCII in parole RFC 2047 di al massimo 75 caratteri; caratteri di controllo e a capo diventano spazi; voci vuote, virgole finali e gruppi vuoti spariscono; righe piegate a 78 byte tra le mailbox, mai dentro virgolette o `<…>`. Un header senza voci valide non viene scritto. Il From è una sola mailbox: un nome con una virgola non quotata resta intero. Reply-To non è scritto da DreaMail. Lo stesso parser legge To e Cc per i `RCPT TO` SMTP dei messaggi firmati o cifrati e per i destinatari della cifratura: un nome tra virgolette con `\"` e una virgola resta un solo destinatario, quello mostrato (prima diventava un destinatario nascosto). (2) **Bozze**: Gmail sul web salva la bozza con quello che c'è e segnala l'errore solo all'invio, ma l'API rifiuta l'intera bozza per una sola mailbox malformata. Quindi la copia su Gmail esce senza le voci non valide: nel compose aperto restano come chip rossi, alla chiusura (anche dopo un autosave silenzioso) o al caricamento dall'Outbox un banner le nomina. Scelta diversa da Gmail sul web, dove il chip rosso resta anche nella bozza: conservarle sul server avrebbe richiesto un header privato o una migrazione del database. Il testo della bozza non si perde mai. (3) **Outbox**: una bozza che Gmail rifiuta resta nell'Outbox e non ferma le altre; solo la rete assente o un account da riautorizzare fermano il giro. Il banner nomina la bozza e dice cosa fare; il motivo di Gmail, accorciato, viene solo dopo, tra parentesi. Torna solo quando la bozza cambia. Nessun log. (4) **Invio**: come Gmail, una voce non valida in To, Cc o Bcc ferma l'invio prima della rete con "The address “…” in the “…” field was not recognized. Please make sure that all addresses are properly formed."; il compose resta aperto. Lo stesso controllo è nello store (invii programmati e da MCP), prima del permesso SMTP e della passphrase quando Firma o Cifra sono attivi, e in `create_draft` di MCP, che restituisce l'errore invece di salvare una bozza senza quel destinatario. |

## docs/registro-decisioni.md: Versioni

| 2026-12-04 | **0.72** | Aggiunta DEC-130: header di indirizzo costruiti secondo RFC 5322/2047; bozze salvate senza le voci non valide, invio fermato come Gmail, coda dell'Outbox che non si blocca. |
