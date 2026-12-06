# fix/search-suggestions-account-scope

## docs/piano-sviluppo.md: Stato

| — | `fix/search-suggestions-account-scope` | — | Unito (livello a basso rischio): i suggerimenti della ricerca restano dell'account in vista, come Gmail. Con un solo account selezionato, il menu della ricerca (contatti e conversazioni, anche con il campo vuoto), il filtro Da e i campi indirizzo della scrittura (account Da della bozza; invitati: calendario scelto) usano solo i contatti di quell'account: i contatti ricavati dalla posta (ora tenuti per account, `ContactMiner.ranking`) e i contatti Google salvati e «altri» di quell'account. Con la vista unificata restano tutti, come i VIP, che non sono per account. Le conversazioni suggerite (`ThreadTypeahead`) prima ignoravano l'account: ora lo filtrano; i risultati completi erano già per account. Nessuna migrazione. Test unitari e UI (account demo secondo). Prove manuali: C-239. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-239** Suggerimenti di ricerca per account (branch `fix/search-suggestions-account-scope`), su un account reale con due account: selezionare Personale, premere `/` e scrivere il nome di un contatto che esiste solo in Lavoro (posta o rubrica Google): né il contatto né le sue conversazioni compaiono nel menu. Con il campo vuoto, i tre contatti proposti sono di Personale. Selezionare Lavoro: valgono i suoi. Selezionare «Tutti gli account»: compaiono entrambi. In una nuova scrittura con Da = Personale, i campi A, Cc e Ccn suggeriscono solo contatti di Personale; cambiando Da in Lavoro, quelli di Lavoro.

## CHANGELOG.md: Unreleased

- **Search suggestions stay in the account you are viewing.** With one
  account selected, the search dropdown (contacts and conversations), the
  From filter and the address fields of a new message (the From account)
  suggest only that account's contacts and mail, as Gmail does. The unified
  view still suggests from every account.

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **1.05** | Nessuna nuova decisione: i suggerimenti di ricerca e di completamento seguono l'account in vista (come Gmail); i VIP restano globali. |
