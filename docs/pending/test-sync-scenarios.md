# test/sync-scenarios

## docs/piano-sviluppo.md: Stato

| — | `test/sync-scenarios` | — | Unito (livello standard: sync): test di passate intere di `SyncEngine` con un Gmail finto (risposte per percorso e in sequenza) e un database in memoria, grazie a un init che riceve client e database (quello attuale vi delega, nessun cambio di comportamento). Scenari: history scaduta (404) → ricostruzione, poi la history riparte dal nuovo id; errore sulla seconda pagina → checkpoint e righe invariati; account rimosso durante una passata → nessuna riga rimasta per l'account. Un `pageToken` ripetuto in `history.list` e in `drafts.list` ferma la lettura con un errore invece di ciclare (A8). Un `historyId` ricevuto si adotta solo se è un numero e non è minore del checkpoint; altrimenti si tiene il vecchio e la passata continua (A9, DEC-158). D2 valutato, non necessario: le passate sono serializzate e la rimozione dell'account chiama prima `cancelSync`. Idee da Postie (`Tests/GmailSyncTests.swift`, `Postie/Gmail/GmailSync.swift`, commit bb09ec2), adattate. Nessuna prova manuale. |

## CHANGELOG.md: Unreleased

- **Sync stops on a looping page and ignores bad history ids.** A Gmail
  history or drafts listing that sends a page token it already sent stops
  with an error instead of reading forever. A history id from Gmail that is
  not a number, or lower than the one already saved, is not stored; the
  sync goes on from the saved one.

## docs/registro-decisioni.md: Decisioni

| DEC-158 | **Sync: un `historyId` non valido si scarta, la passata continua** | Un `historyId` restituito da `history.list` sostituisce il checkpoint salvato solo se si converte in `UInt64` e non è minore, confrontato come numero (non come stringa). Altrimenti non si adotta ma la passata non si ferma: i record letti si applicano e resta il checkpoint di partenza, così la passata successiva rilegge la stessa history (applicarla di nuovo è innocuo). Postie invece interrompe la sincronizzazione; qui si sceglie di continuare perché un id sbagliato non rende sbagliati i record, e fermarsi lascerebbe la casella ferma finché Gmail non risponde bene. Vale solo per gli id di `history.list`; l'id di `profile` (prima sincronizzazione e ricostruzione dopo 404) resta com'è. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.99** | Aggiunta DEC-158 (sync: un `historyId` non valido si scarta, la passata continua). |
