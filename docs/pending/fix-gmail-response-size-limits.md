# fix/gmail-response-size-limits

## docs/piano-sviluppo.md: Stato

| — | `fix/gmail-response-size-limits` | — | Unito (livello standard): limiti espliciti su risposte e messaggi Gmail prima della decodifica (issue #384, DEC-200). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-301** Limiti Gmail, nessun messaggio reale rifiutato (branch `fix/gmail-response-size-limits`, DEC-200): con un account di prova, un messaggio con allegati vicino a 25 MB e uno con molti allegati si sincronizzano e si aprono come prima; il log diagnostico non ha righe `GMAIL-LIMIT`.
- ☐ **C-302** Messaggio oltre un limite (branch `fix/gmail-response-size-limits`): con un messaggio di prova oltre un limite (p. es. migliaia di parti MIME), la sincronizzazione completa il resto della casella, la riga di stato conta il messaggio come non scaricato e il log diagnostico ha una riga `GMAIL-LIMIT ... limit=mimeParts` senza indirizzi né contenuto.
- ☐ **C-303** Apertura di un messaggio oltre un limite (branch `fix/gmail-response-size-limits`): aprirlo mostra "This message is too large for DreaMail to read. Open it in Gmail." e l'app non si blocca.

## CHANGELOG.md: Unreleased

- **Safe limits on what Gmail sends.** A message past generous size limits
  (128 MB response, 1 MB of headers, 5,000 MIME parts, 100 nesting levels,
  all well above Gmail's own) is skipped and counted as not downloaded,
  instead of being decoded whole; the rest of the sync goes on.

## docs/registro-decisioni.md: Decisioni

| DEC-200 | **Limiti su risposte e messaggi Gmail, sopra i limiti di Gmail** | Prima di decodificare, DreaMail rifiuta: una risposta oltre 128 MiB (Gmail riceve messaggi fino a 70 MB dopo la codifica, Enterprise Plus; 50 MB negli altri casi; in `format=raw` il base64url aggiunge 4/3, circa 93 MB), un blocco di intestazioni oltre 1 MiB (Gmail: 500 KB per tutte le intestazioni), più di 5.000 parti MIME (Gmail: 500 allegati per messaggio) o più di 100 livelli di annidamento (Gmail non lo documenta; è il `mime_nesting_limit` predefinito di Postfix). Un messaggio oltre un limite è saltato come un 4xx permanente per messaggio: va in `MissingMessages`, la riga di stato lo conta come non scaricato, il resto della sincronizzazione prosegue e il log diagnostico registra solo quale limite. Un batch oltre il limite ricade sulle richieste singole. In una conversazione scaricata intera (posta più vecchia, `threads.get`) il messaggio oltre un limite è tolto e il resto della conversazione resta. Fonti: knowledge.workspace.google.com/admin/gmail/gmail-receiving-limits-in-google-workspace e support.google.com/a/answer/14016360 (consultate il 2026-12-11). Issue #384. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.22** | Aggiunta DEC-200: limiti su risposte e messaggi Gmail. |
