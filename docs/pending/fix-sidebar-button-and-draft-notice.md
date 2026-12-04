# fix/sidebar-button-and-draft-notice

## docs/piano-sviluppo.md: Stato

| — | `fix/sidebar-button-and-draft-notice` | — | Unito (bozze; livello standard; review ponytail e audit di sicurezza): nella barra c'è un solo pulsante sidebar, il nostro, con il tooltip "Hide Sidebar (⌃⌘S)" / "Show Sidebar (⌃⌘S)"; il pulsante di sistema di `NavigationSplitView` è tolto sulla colonna della sidebar, dove Apple lo documenta, oltre che sullo split view. UI test che conta i pulsanti e legge il tooltip nei tre layout, sidebar visibile e nascosta. Bozze con un destinatario non valido, come Gmail: nessun avviso al salvataggio, all'autosave o al caricamento dall'Outbox; la voce viaggia nell'header `X-DreaMail-Invalid-Recipients` e torna nella bozza riletta, così il chip rosso resta anche dopo un riavvio (To e Cc; una voce di Bcc no, perché una bozza inviata da Gmail porterebbe l'header ai destinatari); l'invio la rifiuta come prima (C-149). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-148** Un solo pulsante sidebar (branch `fix/sidebar-button-and-draft-notice`): in lista, tre pannelli e conversazione stretta, con la sidebar visibile e nascosta, nella barra c'è un solo pulsante sidebar; il tooltip dice "Hide Sidebar (⌃⌘S)" o "Show Sidebar (⌃⌘S)" secondo lo stato; nessun "Hide Sidebar" senza scorciatoia.
- ☐ **C-149** Bozze con un destinatario non valido senza avviso (branch `fix/sidebar-button-and-draft-notice`); sostituisce i punti (1) e (2) di C-147, che chiedevano il banner: (1) nel compose scrivere `nobody@` nel To e una virgola: il chip è rosso; chiudere con Esc: la bozza compare in Drafts con il solo "Draft saved", nessun avviso nomina `nobody@`; riaprirla: `nobody@` è ancora un chip rosso; chiudere e riaprire DreaMail e riaprire la bozza: il chip rosso c'è ancora (su Gmail sul web la bozza mostra solo gli indirizzi validi); (2) con la rete spenta, scrivere una bozza con un indirizzo valido e uno incompleto, chiuderla, riaccendere la rete: la bozza arriva in Drafts senza avvisi sull'indirizzo incompleto, l'Outbox si svuota e la bozza riaperta ha ancora il chip rosso; (3) Invia con il chip rosso: il messaggio resta nel compose con "The address … was not recognized".

## CHANGELOG.md: Unreleased

- **One sidebar button.** The system sidebar button no longer shows next
  to DreaMail's own in the toolbar; the one left reads "Hide Sidebar
  (⌃⌘S)" / "Show Sidebar (⌃⌘S)" in every layout.
- **Drafts keep an incomplete address, without a banner.** As in Gmail,
  a draft with an entry such as `name@` is saved as it is: no banner names
  it, and the red chip is still there when the draft is reopened, also
  after a relaunch. Send still stops with Gmail's "was not recognized"
  message.
