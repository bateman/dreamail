# feature/contacts-people-sync

## docs/piano-sviluppo.md: Stato

| — | `feature/contacts-people-sync` | — | Unito (livello standard; review ponytail full e audit di sicurezza): K2 del piano `docs/plans/2026-12-05-parked-work-analysis.md`. Consenso Google Contacts separato per account (Impostazioni → Account → Google Contacts, "Connect…"), con un proprio refresh token nel Portachiavi (`contactsRefreshToken.<account>`), come Calendar e Chat; scope `contacts` e `contacts.other.readonly` (DEC-145). Nuova cache cifrata (migrazione v94: tabelle `contactAccount` e `contact`): sincronizzazione completa al consenso, poi incrementale con il sync token dopo ogni sincronizzazione della posta (al più ogni 5 minuti per account), di nuovo completa su token scaduto (HTTP 410 o `EXPIRED_SYNC_TOKEN`); cancellazioni da `metadata.deleted`; paginazione limitata a 100 pagine da 1000; su 429 e altri errori pausa con backoff (da 1 minuto a 1 ora, mai meno di `Retry-After`). Il completamento unisce contatti salvati (prima i preferiti, poi per peso nella posta), posta (ContactMiner invariato) e "Altri contatti". Senza consenso resta com'è. Cancellata alla disconnessione e alla rimozione dell'account; fuori da contesto AI, MCP, ricerca e log. Demo: contatti finti su trasporto finto. Test unitari (richieste, paginazione, sync token e scadenza, cancellazioni, unione e ordinamento, purge, scope) e test UI con la demo. Prova manuale: C-220. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-220** Google Contacts (branch `feature/contacts-people-sync`, DEC-145): in Impostazioni → Account → Google Contacts premi "Connect…"; Google chiede solo "contatti" e "altri contatti" (nessuna directory); dopo il consenso la riga dice "Connected". Nel campo A di un nuovo messaggio l'inizio del nome o dell'indirizzo di un contatto salvato mai scritto via mail compare tra i suggerimenti, così come una persona di "Altri contatti"; un contatto salvato e preferito viene prima. Un contatto cancellato in Google Contacts sparisce dai suggerimenti entro una sincronizzazione (qualche minuto). "Disconnect" lo toglie: i suggerimenti tornano quelli della sola posta. Un consenso dato con un altro account Google viene rifiutato.

## CHANGELOG.md: Unreleased

- **Address suggestions from Google Contacts.** Settings → Accounts → Google
  Contacts → Connect… gives DreaMail read access to the account's saved
  contacts and "Other contacts" (a separate consent per account). Typing in
  To, Cc or Bcc then suggests them too: saved contacts first, starred ones
  on top, then people from your mail, then other contacts. Without the
  consent suggestions work as before. Contacts are kept in the encrypted
  database, deleted on disconnect or account removal, and never sent to AI
  or MCP.

## docs/registro-decisioni.md: Decisioni

| DEC-145 | **Contatti Google: scope `contacts` + `contacts.other.readonly`, consenso separato per account, fuori da AI e MCP** | Il completamento degli indirizzi legge i contatti salvati (`people.connections.list`) e gli "Altri contatti" (`otherContacts.list`) con un consenso Google separato per account e un proprio refresh token nel Portachiavi, come Calendar (DEC-104) e Chat (DEC-117). Il 5 dicembre 2026 il proprietario ha scelto `contacts` (lettura e scrittura) al posto di `contacts.readonly`, così la modifica dei contatti in un PR futuro non richiede un nuovo consenso; per ora DreaMail legge soltanto. Nessuno scope di directory (`directory.readonly`). Una cache locale cifrata per account (nome risorsa, origine, nome, indirizzi, URL della foto, preferito, aggiornamento) si sincronizza con i sync token della People API, si cancella alla disconnessione e alla rimozione dell'account, e resta fuori da contesto AI, MCP, ricerca e log, come DEC-113 e DEC-121. Ordinamento: salvati (preferiti, poi peso nella posta), poi posta, poi "Altri contatti". |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.86** | Aggiunta DEC-145: contatti Google (salvati e "Altri contatti") nel completamento degli indirizzi, con consenso separato per account (K2). |
