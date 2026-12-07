# feature/chat-minimize-emoji

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-minimize-emoji` | — | Unito (livello a basso rischio): pannello Chat come Gmail Chat: "–" riduce il pannello alla sua barra (nome della conversazione e badge) e un clic lo riapre com'era (conversazione, bozza, scorrimento), stessa barra del pannello Contatti; le faccine di testo (":)", ":D", "<3", …) diventano emoji a fine parola o all'invio, ⌘Z le annulla; il pulsante emoji della barra di scrittura apre il selettore compatto delle reazioni invece del Visualizzatore caratteri. Correzione: una conversazione mostrata (pannello aperto o riaperto su di essa, messaggio arrivato mentre è a schermo, app tornata in primo piano) si segna come letta, non solo scegliendola dall'elenco. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-246** Chat, riduci ed emoji (branch `feature/chat-minimize-emoji`): apri una conversazione, scrivi metà messaggio senza inviarlo, premi "–" nell'intestazione: resta una barra con il nome della conversazione e il badge; un clic sulla barra (o sul pulsante Chat della barra laterale) riapre il pannello sulla stessa conversazione, con la bozza e lo scorrimento di prima. Scrivi ":)" e uno spazio: diventa 🙂; ⌘Z una volta riporta ":) " con il cursore in fondo; "a:b" e "http://" restano testo, e dentro `codice` nulla cambia. Il pulsante faccina della barra di scrittura apre il selettore compatto (ricerca e categorie) delle reazioni; l'emoji scelta entra al cursore e il cursore resta nel campo; Modifica → Emoji e simboli apre ancora il Visualizzatore caratteri. Con un messaggio nuovo in una conversazione lasciata aperta e il pannello chiuso, il pulsante Chat ha il badge rosso: aprilo, il pannello si apre su quella conversazione e il badge sparisce entro qualche secondo, senza tornare all'elenco.

## CHANGELOG.md: Unreleased

- **Chat: minimize, emoticons and the emoji picker, as Gmail Chat.** A "–"
  button in the Chat panel's header collapses it to a bar with the
  conversation's name and the unread badge; a click on the bar (or on the
  rail's Chat button) brings it back as it was, half-typed draft and scroll
  position included. Text emoticons become emoji once the word ends or on
  sending (":)" → 🙂, ":(" → 🙁, ":D" → 😀, ";)" → 😉, ":P" → 😛, ":O" → 😮,
  "<3" → ❤️, ":'(" → 😢, "XD" → 😆), never inside a word, a link or code;
  one ⌘Z gives the typed text back. The composer's emoji button opens the
  same compact picker as reactions (search and categories) and inserts at the
  caret; the system Character Viewer stays in Edit → Emoji & Symbols.
- **Chat: a conversation on screen is marked read.** Opening the panel onto
  the conversation left open, restoring it from the bar, a message arriving
  while it is shown, or the app coming back to the front now marks it read
  (and clears the rail's badge), as Gmail does; before, only picking it from
  the list did. Never while the panel is closed or minimized, or the app is
  in the background.
