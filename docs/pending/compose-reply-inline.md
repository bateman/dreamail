# compose/reply-inline

## docs/piano-sviluppo.md: Stato

| — | `compose/reply-inline` | — | Unito (livello standard): rispondi, rispondi a tutti e inoltra da una conversazione aperta si aprono dentro la conversazione, come in Gmail web, nel pannello di lettura, nella vista a conversazione intera e nel layout compatto. Causa della segnalazione: la scheda in linea era posizionata rispetto alla colonna della posta ma disegnata in un overlay che comprende anche la barra degli account (e la striscia della barra laterale), quindi finiva spostata a sinistra, sopra l'elenco, e sembrava la finestra mobile; inoltre gli inoltri erano sempre mobili. Ora l'overlay in linea ha la larghezza della colonna della posta; `ComposePlacement.preferred` confronta la conversazione aperta (`openedThreadId`), non la riga evidenziata, e non esclude più gli inoltri; lo spazio riservato in fondo al pannello e il passaggio a scheda mobile quando si apre un'altra conversazione seguono la stessa regola (con Ask AI aperto la riga evidenziata può restare diversa da quella aperta). Restano mobili i messaggi nuovi e le risposte senza conversazione a schermo. Test: `ComposePlacementTests`, `ReplyInlineUITests`. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-275** Risposta e inoltro in linea (branch `compose/reply-inline`): con il pannello di lettura visibile aprire una conversazione e premere Rispondi, poi (chiusa la bozza) Inoltra. Entrambe le schede si aprono in fondo alla conversazione, dentro la sua colonna, senza coprire l'elenco. Ripetere nella vista a conversazione intera (⌘↩) e con la finestra stretta (layout compatto). Il pulsante "Pop out" sposta la bozza nella finestra mobile; ⇧⌘↩ apre e chiude l'affiancamento; un messaggio nuovo resta mobile.

## CHANGELOG.md: Unreleased

- **Replies and forwards open inside the conversation, as in Gmail.**
  Reply, reply all and forward from an open conversation now dock under
  it in the reading pane, the full conversation view and the compact
  layout. The inline card used to sit too far left, over the thread list,
  where it looked like the floating window, and forwards always floated.
  New mail still opens in the floating window; the pop-out button moves a
  reply out.
