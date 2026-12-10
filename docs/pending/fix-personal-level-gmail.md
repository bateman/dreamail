# fix/personal-level-gmail

## docs/piano-sviluppo.md: Stato

| — | `fix/personal-level-gmail` | — | Unito (livello standard): livello personale e marcatore di importanza come Gmail web (DEC-196, precisa DEC-170). Gli indirizzi "Send mail as" accettati dell'account contano come "tu": salvati per account (migrazione v102, tabella `ownAddress`) a ogni lettura riuscita di sendAs; quando cambiano, i livelli delle conversazioni già scaricate si ricalcolano dagli A/Cc salvati (la stessa passata della migrazione v100), e la derivazione delle conversazioni li usa. Con marcatori e indicatori attivi, un solo marcatore dopo la stella: › o » pieni blu se importante, contorno grigio se no, il tag se non c'è livello; il clic cambia l'importanza e il testo di accessibilità li unisce ("Important. Sent only to me"). Con i soli indicatori, chevron grigi senza clic. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-288** Livello personale per gli alias (branch `fix/personal-level-gmail`, DEC-196), con un account Gmail che ha un alias "Send mail as" verificato e "Show personal level indicators" attivo: una mail indirizzata solo all'alias mostra », una all'alias e ad altri mostra ›, già all'avvio dopo l'aggiornamento (anche per la posta scaricata prima) e uguale a Gmail web sulla stessa conversazione. Una lista di distribuzione all'alias non mostra nulla.
- ☐ **C-289** Marcatore unico (branch `fix/personal-level-gmail`, DEC-196), con marcatori e indicatori attivi, in tema chiaro e scuro, densità comoda e compatta, elenco largo e stretto: dopo la stella c'è un solo marcatore, » o › pieni blu per le conversazioni importanti e a contorno grigio per le altre, il tag per quelle senza livello; i marcatori restano allineati in colonna. Un clic cambia l'importanza; il suggerimento dice anche "Sent only to me" o "Sent to me and others". Con i marcatori spenti e gli indicatori attivi restano solo i chevron grigi, senza clic; con entrambi spenti nulla. Nella lettura, accanto all'oggetto, il tag come prima.

## CHANGELOG.md: Unreleased

- **Personal level indicators as in Gmail.** Mail sent to one of your Gmail
  "Send mail as" addresses now shows › or », also for mail already
  downloaded. With importance markers and indicators both on, the row shows
  one marker after the star, as Gmail web does: the chevrons, filled blue
  when important and grey outline when not.

## docs/registro-decisioni.md: Decisioni

| DEC-196 | **Precisa DEC-170: alias contati e un solo marcatore, come Gmail web** | Il livello personale conta come "tu" l'indirizzo dell'account e i suoi indirizzi "Send mail as" (principale e alias con verifica "accepted"), come Gmail; "solo tu" vale quando A e Cc contengono solo indirizzi tuoi. Gli indirizzi si salvano per account a ogni lettura riuscita di sendAs (una lettura fallita non li cancella) e un cambiamento ricalcola i livelli delle conversazioni già scaricate. Account non Gmail: nessun elenco di alias, solo l'indirizzo dell'account. Con marcatori e indicatori attivi c'è un solo marcatore dopo la stella, come in Gmail web: il livello ne dà la forma (un chevron tu e altri, due solo tu; il tag senza livello), l'importanza il riempimento (blu pieno o contorno grigio); clic e testo di accessibilità sono uno. Con i soli indicatori restano chevron grigi senza clic (la pagina di aiuto non lo descrive; si segue il Gmail web osservato). Nella lettura accanto all'oggetto resta il solo tag di importanza: Gmail web non vi mostra il livello. |

## docs/registro-decisioni.md: Versioni

| 2026-12-10 | **1.18** | Aggiunta DEC-196: livello personale con gli alias "Send mail as" e un solo marcatore (precisa DEC-170). |
