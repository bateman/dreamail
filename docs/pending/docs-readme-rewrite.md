# docs/readme-rewrite

## docs/piano-sviluppo.md: Stato

| — | `docs/readme-rewrite` | — | Unito (livello basso rischio): README riscritto sul sito (struttura, funzioni, testi); installazione dallo zip delle release con il passaggio Gatekeeper, aggiornamenti dall'app, impostazione Google con Calendar, Contacts, Chat e OpenPGP; tolti MishMail, la sezione licenza e i dettagli di firma e costi. |

## CHANGELOG.md: Unreleased

- **README rewritten.** It follows the website: install from the release zip, updates from the app, the one-time Google setup and the features. The About panel's credit reads "Based on MishMail.", linked to its GitHub page.

## docs/registro-decisioni.md: Decisioni

| DEC-197 | **Tolto `OldProductNameTests` (precisa DEC-069)** | Il fork è staccato da MishMail: nessun codice arriva più dall'upstream, quindi il nome vecchio non può tornare per una fusione. Il test, che vietava il nome nell'albero del prodotto con un elenco di righe ammesse, costringeva solo a tenere quell'elenco allineato a ogni modifica del README. Restano il credito nel README e nel pannello About, che ora dice solo "Based on MishMail." con il nome collegato alla pagina GitHub del progetto, senza il nome dello sviluppatore. Decisione del proprietario. |

## docs/registro-decisioni.md: Versioni

| 2026-12-10 | **1.19** | Aggiunta DEC-197: tolto `OldProductNameTests`, il fork è staccato. |
