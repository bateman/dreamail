# fix/google-query-plus-encoding

## docs/piano-sviluppo.md: Stato

| — | `fix/google-query-plus-encoding` | — | Unito (livello standard: rete): il `+` nei parametri delle richieste a Gmail e a People API parte come `%2B` (Google legge un `+` nudo come spazio), con un solo helper condiviso anche da Calendar e Chat; ogni id nei percorsi Gmail e nel batch è codificato come un solo segmento. Idea da Postie (`Postie/Gmail/GmailAPI.swift`, commit bb09ec2), adattata. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-230** Ricerca sul server con `+` (branch `fix/google-query-plus-encoding`), con un account reale: in DreaMail cerca `from:` un indirizzo con `+` (es. `from:nome+tag@gmail.com`) e poi una query con `+parola`; ripeti le stesse ricerche in Gmail web. I risultati coincidono; prima della correzione la ricerca con `+` dava risultati diversi o nessuno.

## CHANGELOG.md: Unreleased

- **Searches with `+` find the right mail.** A server search such as
  `from:name+tag@example.com` or `+word` reached Gmail with the `+` read
  as a space; it now reaches Gmail as typed. Page and sync tokens of Gmail
  and Google Contacts that contain `+` are sent intact too.
