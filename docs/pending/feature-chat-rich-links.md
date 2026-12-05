# feature/chat-rich-links

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-rich-links` | — | Unito (livello a basso rischio; review ponytail full): chip dei rich link e link nudi nel pannello Google Chat (PR C2 del piano `docs/plans/2026-12-05-parked-work-analysis.md`, DEC-143). Le annotazioni `RICH_LINK` (file Drive, spazio Chat, messaggio Gmail, Meet, evento Calendar) compaiono sotto il messaggio come chip con l'icona del tipo e il link; un clic apre il link nel browser con la regola dei link di Chat (solo http e https). Nessuna chiamata di rete: l'API non dà il titolo. Un URL nudo nel testo diventa un link cliccabile che mostra il suo host. Decodifica di `richLinkMetadata`, `startIndex` e `length` (unità UTF-16); i chip restano in cache (migrazione v91, colonna `richLinks`). Demo: un messaggio con un link Drive e uno con un URL nudo. Test unitari su decodifica, indici UTF-16 dopo un'emoji, schemi ammessi e link nudi; test UI con il Chat attivo. Prove manuali: C-215. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-215** Rich link e link nudi in Google Chat (branch `feature/chat-rich-links`, DEC-143): in uno spazio o DM con un messaggio che contiene un link Drive (o Meet, Calendar, Chat, Gmail) incollato in Google Chat web, il pannello mostra un chip con l'icona del tipo, il nome del tipo e il link; un clic apre il link nel browser; il testo del messaggio non ripete il link coperto dal chip e, con emoji prima del link, il resto del testo è intatto; un URL scritto nel testo è cliccabile e mostra l'indirizzo con l'host; dopo il riavvio senza rete i chip ci sono ancora.

## CHANGELOG.md: Unreleased

- **Links in Google Chat.** Google Drive, Meet, Calendar, Chat and Gmail
  links in a message show as a chip with the object's icon and the link;
  click it to open it in the browser. Web addresses typed in a message are
  now clickable links. Nothing is fetched to build them, so a chip shows no
  file title.

## docs/registro-decisioni.md: Decisioni

| DEC-143 | **Google Chat: chip dei rich link senza titolo, link nudi come link** | PR C2 del piano del 5 dicembre 2026. L'annotazione `RICH_LINK` porta `uri` e `richLinkType` ma nessun titolo: il chip mostra l'icona del tipo (Drive, spazio Chat, Gmail, Meet, Calendar), il nome del tipo e il link, e non chiama la rete (DEC-121 invariata). Come Google Chat web, il chip sta sotto il testo e il link coperto dall'annotazione esce dal testo quando `startIndex` e `length` (unità UTF-16, controllate contro l'indirizzo) lo indicano; i chip Workspace hanno lunghezza 0 e il testo resta com'è (l'indirizzo vi compare come link nudo); un messaggio che è solo il link mostra solo il chip. Solo http e https, con la regola dei link di Chat (host in punycode, niente user-info nell'indirizzo mostrato), al massimo 10 per messaggio. I chip restano in cache come JSON nella colonna `richLinks` dei messaggi (migrazione v91), con la stessa conservazione del messaggio (DEC-119). Gli URL nudi (`https://`, `http://`, `www.`) diventano link con lo stesso rilevamento della posta, senza stile al loro interno (un `_` nel percorso non mette in corsivo) e mai nel codice; `formattedText` non si usa, per tenere un solo percorso di analisi. |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.81** | Aggiunta DEC-143 (Google Chat: rich link e link nudi). |
