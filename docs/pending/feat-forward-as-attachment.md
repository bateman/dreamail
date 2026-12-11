# feat/forward-as-attachment

## docs/piano-sviluppo.md: Stato

| — | `feat/forward-as-attachment` | — | Unito (livello standard): "Forward as attachment" come in Gmail web, nel menu ⋮ e nel menu contestuale di un messaggio, nel menu contestuale di una riga (anche su più righe selezionate) e nel More (⋮) della barra di selezione, ora sempre visibile. Ogni originale va come `message/rfc822` dai byte di `format=raw` (DEC-205). Chiude #402. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-315** Inoltra come allegato da un messaggio (branch `feat/forward-as-attachment`, DEC-205): ⋮ di un messaggio → "Forward as attachment" apre un compose flottante con A vuoto, oggetto "Fwd: <oggetto>" e un allegato "<oggetto>.eml"; Send resta in attesa finché l'allegato arriva. Inviato a sé stessi, Gmail mostra il messaggio allegato sotto il corpo con mittente, intestazioni e allegati originali; "Show original" del messaggio ricevuto conserva tutte le intestazioni `Received:` dell'originale.
- ☐ **C-316** Inoltra come allegato da più conversazioni (branch `feat/forward-as-attachment`, DEC-205): selezionate due conversazioni, More (⋮) della barra → "Forward as attachment" (e lo stesso dal clic destro su una riga selezionata) apre un compose con oggetto vuoto e un .eml per ogni messaggio non bozza delle due conversazioni; con allegati oltre 25 MB in tutto il compose lo dice.
- ☐ **C-317** Inoltra come allegato un messaggio cifrato OpenPGP e bozza (branch `feat/forward-as-attachment`, DEC-205): l'.eml allegato contiene il testo cifrato così come ricevuto, mai il testo decifrato, con Encrypt acceso o spento; scritto qualcosa e chiuso il compose, la bozza riaperta ha ancora l'.eml.

## CHANGELOG.md: Unreleased

- **Forward as attachment, as in Gmail.** A message's ⋮ menu and
  right-click menu, a conversation's right-click menu and the More (⋮) menu
  of a selection have "Forward as attachment". It opens a new message with
  each original attached as an .eml file, exactly as received: every header,
  part and attachment intact, so an IT or abuse desk can read the original
  headers. One message gets the subject "Fwd: …"; several leave it empty.

## docs/registro-decisioni.md: Decisioni

| DEC-205 | **Inoltra come allegato: l'originale grezzo, come Gmail** | Come Gmail web: un messaggio nuovo (A vuoto, nuova conversazione) con ogni originale allegato come `message/rfc822` "<oggetto>.eml" (nome ripulito come "Download message"), dai byte di `format=raw` scaricati all'apertura del compose (Send attende, come per gli allegati di un inoltro). Oggetto "Fwd: …" per un messaggio, vuoto per più messaggi (la guida di Gmail chiede di scriverlo). Da una conversazione della lista si allegano tutti i suoi messaggi tranne le bozze, come "Forward all"; le copie nel Cestino di conversazioni vive restano fuori (DEC-081). Un messaggio cifrato va come ricevuto, mai decifrato. La parte allegata va in 7bit o 8bit (RFC 2046 §5.2.1), in base64 solo se non può viaggiare a righe (NUL, CR isolato, riga oltre 998 byte, non UTF-8) e, firmata o cifrata, se non è ASCII. Oltre i 25 MB di allegati Gmail usa Drive, che DreaMail non ha: il compose lo dice e non blocca. Il More (⋮) della barra di selezione è ora sempre visibile per contenere la voce. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.26** | Aggiunta DEC-205: inoltra come allegato, l'originale grezzo come `message/rfc822`. |
