# fix/thread-scroll-hang

## docs/piano-sviluppo.md: Stato

| — | `fix/thread-scroll-hang` | — | Unito (livello standard): blocco dell'app (thread principale al 100%, Uscita forzata dopo 135 s, v0.8.3) con una risposta in linea aperta, dopo alcuni Focus Conversation, l'affiancamento (⇧⌘↩) e l'uscita con le frecce. Lo spindump mostrava il setter della `.scrollPosition(id:)` di `ThreadDetailView` scritto durante il layout. Riprodotto con il demo: la colonna affiancata che esce alternava l'ancora fra nil e l'id del messaggio a ogni frame, e ogni scrittura (`@Observable`) rifaceva il layout. L'ancora non è più osservabile: è letta solo per la posizione iniziale, gli spostamenti del programma passano già da `ScrollViewProxy.scrollTo`. Nuovo UI test `SplitComposeUITests.testFocusTogglesThenSplitAndBackStayResponsive`. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-264** Nessun blocco uscendo dall'affiancamento (branch `fix/thread-scroll-hang`): in una conversazione con più messaggi, Rispondi in linea, premi Focus Conversation (frecce nella barra) più volte, poi ⇧⌘↩ e "Exit Side by Side": l'app risponde subito e la bozza resta; scorrendo la conversazione, l'apertura si posiziona ancora sull'ultimo messaggio come prima.

## CHANGELOG.md: Unreleased

- **No more freeze when leaving side by side.** With an inline reply open,
  toggling Focus Conversation, then side by side (⇧⌘↩) and back could hang
  the app for good: the conversation's scroll position was written during
  layout and each write laid it out again.
