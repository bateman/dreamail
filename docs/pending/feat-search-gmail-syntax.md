# feat/search-gmail-syntax

## docs/piano-sviluppo.md: Stato

| — | `feat/search-gmail-syntax` | — | Unito (livello standard): ricerca locale con la sintassi di Gmail (#381): `OR`, `{}`, parentesi, `-`, frase esatta, `+parola`, `cc:`, `bcc:`, `filename:`, `rfc822msgid:`, `older_than:`/`newer_than:`, `older:`/`newer:`, `has:userlabels`/`nouserlabels`, `in:archive`, `in:snoozed`, `is:muted`, alias di sistema per `label:`, `from:me`/`to:me`, accenti ignorati; gli operatori a cui i dati locali non rispondono vanno alla ricerca di Gmail (DEC-201, DEC-202). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-304** Ricerca con OR e negazione (branch `feat/search-gmail-syntax`, DEC-201): `from:amy OR from:david` elenca le conversazioni di entrambi; `{from:amy from:david}` dà lo stesso elenco; `cena -film` toglie quelle che nominano "film"; `(from:amy OR from:david) is:unread` tiene solo le non lette dei due.
- ☐ **C-305** Frase esatta e accenti (branch `feat/search-gmail-syntax`): `"cena e film"` trova solo l'oggetto con le parole in quell'ordine; `caffe` e `subject:caffe` trovano un oggetto con "caffè"; `filename:menu` trova un allegato "Menù.pdf".
- ☐ **C-306** Date relative e alias (branch `feat/search-gmail-syntax`): `newer_than:2d` elenca solo la posta degli ultimi due giorni, `older_than:1y` solo quella più vecchia di un anno; `label:unread`, `label:starred` e `label:inbox` danno gli stessi risultati di `is:unread`, `is:starred` e `in:inbox`.
- ☐ **C-307** Operatori solo di Gmail (branch `feat/search-gmail-syntax`, DEC-201): con un account collegato, `larger:5M` (o `list:…`, `deliveredto:…`, `has:drive`) avvia da solo "Search all of Gmail" e la lista mostra le conversazioni che Gmail restituisce, non un risultato locale; senza rete la lista resta vuota con "Search all of Gmail".
- ☐ **C-308** Etichette annidate (branch `feat/search-gmail-syntax`, DEC-202): per l'etichetta "Progetti/Alfa", `label:progetti-alfa` e `label:"Progetti/Alfa"` la trovano, `label:alfa` no, come Gmail.

## CHANGELOG.md: Unreleased

- **Gmail's search syntax in local search.** Search now understands `OR`,
  `{ }`, parentheses, `-` to exclude, `"exact phrases"`, `+word`, `cc:`,
  `bcc:`, `filename:`, `rfc822msgid:`, `older_than:` / `newer_than:`,
  `older:` / `newer:`, `has:userlabels` / `has:nouserlabels`, `in:archive`,
  `in:snoozed`, `is:muted`, `from:me` / `to:me`, and `label:unread`,
  `label:starred` and the other system names. Accents no longer matter
  (`caffe` finds "caffè"). Operators that need data DreaMail does not keep
  (`larger:`, `smaller:`, `size:`, `list:`, `deliveredto:`, `has:drive`,
  `AROUND`…) run on Gmail's own search and show what Gmail returns.

## docs/registro-decisioni.md: Decisioni

| DEC-201 | **Ricerca: sintassi di Gmail, e gli operatori senza dati locali vanno a Gmail** | La ricerca locale segue la pagina di Google "Search operators you can use with Gmail" (support.google.com/mail/answer/7190). `OR` (solo in maiuscolo) lega più dell'AND implicito, come in Gmail: `a b OR c` vale `a AND (b OR c)`. Un solo parser a discesa ricorsiva produce un albero che diventa SQL con soli argomenti legati (il testo di ricerca è un confine di fiducia). Gli operatori a cui i dati sul Mac non possono rispondere bene vanno alla ricerca di Gmail ("Search all of Gmail", avviata da sola) e la lista mostra esattamente le conversazioni che Gmail restituisce: `larger:`/`smaller:`/`size:` (la dimensione del messaggio non si salva), `list:` (List-Id non si salva), `deliveredto:` (Delivered-To c'è solo per la posta scaricata dalla v47), `header:`, `has:` drive/document/spreadsheet/presentation/youtube e stelle (leggono il corpo, che non è indicizzato), `category:` reservations/purchases (nessuna etichetta nell'API), ogni altro valore di `is:`/`has:`, e `AROUND` (vicinanza nel corpo; FTS5 ha NEAR ma l'indice copre solo intestazioni). Accenti e maiuscole non contano: il tokenizer FTS li toglie già, e gli operatori con LIKE confrontano testo ripiegato. `in:snoozed` e `is:muted` usano posticipo e silenzio di questo Mac (l'API non li espone). |
| DEC-202 | **`label:` con il nome completo, non con la sola foglia** | Gmail cerca un'etichetta annidata con il nome completo ("Progetti/Alfa" come `label:progetti-alfa` o `label:"Progetti/Alfa"`). La pagina di Google sugli operatori non dice che basti il nome della foglia, quindi `label:alfa` non trova "Progetti/Alfa", e il genitore non include le sottoetichette (come già per i chip). `label:unread`, `label:read`, `label:starred`, `label:inbox`, `label:important`, `label:sent`, `label:drafts`, `label:trash`, `label:spam`, `label:snoozed` e `label:muted` valgono come i corrispondenti `is:`/`in:`. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.23** | Aggiunte DEC-201 e DEC-202: sintassi di ricerca di Gmail, operatori senza dati locali alla ricerca di Gmail, `label:` con il nome completo. |
