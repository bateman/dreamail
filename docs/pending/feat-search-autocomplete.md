# feat/search-autocomplete

## docs/piano-sviluppo.md: Stato

| — | `feat/search-autocomplete` | — | Unito (livello standard): completamento nel campo di ricerca come Gmail web: operatori, valori, etichette nella grafia di ricerca di Gmail (un'etichetta annidata anche dal solo nome, `collab` → `label:c-collab`), indirizzi dopo `from:`/`to:`/`cc:`/`bcc:`; testo grigio in linea accettato con Tab; chip "Has attachment", "Last 7 days", "From me"; righe delle conversazioni con parola in grassetto, data e graffetta; ultima riga "All search results for …" con "Press ENTER". |

## docs/piano-sviluppo.md: Prove

- ☐ **C-324** Completamento in linea (branch `feat/search-autocomplete`): `/`, scrivi `label`: la prima riga è `label:unread` con l'icona etichetta e "label" in grassetto; nel campo, dopo il cursore, compare in grigio `:unread` con il tasto "tab"; Tab lo inserisce con il cursore alla fine; senza testo grigio Tab sposta il fuoco come prima.
- ☐ **C-325** Etichetta annidata (branch `feat/search-autocomplete`): con un'etichetta "C/Collab", scrivere `collab` o `label:coll` propone `label:c-collab`; un clic cerca quell'etichetta. Un'etichetta con spazi ("My Stuff") si propone come `label:my-stuff`, anche scrivendo `label:"my st`.
- ☐ **C-326** Chip (branch `feat/search-autocomplete`): scrivi `fattura` e fai clic su "Has attachment": il campo diventa `fattura has:attachment` e la lista mostra i risultati; "Last 7 days" aggiunge `newer_than:7d`, "From me" aggiunge `from:me`.
- ☐ **C-327** Righe e Invio (branch `feat/search-autocomplete`): le conversazioni proposte mostrano l'oggetto con la parola scritta in grassetto, i partecipanti, la data e la graffetta se hanno allegati; l'ultima riga è "All search results for "…"" con "Press ENTER"; Invio senza frecce cerca il testo scritto, ↓ poi Invio usa la prima proposta.

## CHANGELOG.md: Unreleased

- **Search suggestions as in Gmail.** The search field completes operators
  (`label` → `label:unread`), their values, label names in Gmail's search
  spelling (a nested label by its own name: `collab` → `label:c-collab`)
  and addresses after `from:` / `to:`; the rest shows in grey after the
  caret and Tab takes it. Chips under the field add "Has attachment",
  "Last 7 days" or "From me" to the search. Matching conversations show the
  typed word in bold, the date and a paperclip for attachments; the last
  row reads "All search results for …".
