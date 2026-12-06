# feature/contacts-panel

## docs/piano-sviluppo.md: Stato

| — | `feature/contacts-panel` | — | Unito (livello basso rischio): K3 del piano `docs/plans/2026-12-05-parked-work-analysis.md`. Pulsante Contatti nella barra degli account (`person.2`, sopra Chat) che apre un pannello come quello di Chat, in sola lettura: campo di ricerca e due sezioni, "Contacts" (salvati, prima i preferiti, poi per nome) e "Other contacts", per l'account scelto nella barra (o per tutti). Ricerca per sottostringa su nome e indirizzo, senza distinguere maiuscole e accenti. Un clic su una riga apre un nuovo messaggio con l'indirizzo in A. Senza consenso per l'account: stato vuoto con "Connect contacts", che usa il consenso di K2. Esc svuota la ricerca, poi chiude. Nessuna rete nuova; foto, modifica e "aggiungi ai contatti" restano a PR successivi. Demo: i contatti finti di K2. Test unitari (sezioni, ordine, filtro, offerta di consenso) e test UI con la demo. Prova manuale: C-222. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-222** Pannello Contatti (branch `feature/contacts-panel`): nella barra degli account l'icona delle due persone sta sopra Chat (o sopra l'ingranaggio senza Chat). Con Google Contacts collegato il pannello mostra "Contacts" (preferiti per primi) e "Other contacts"; digitando nel campo l'elenco si restringe per nome o indirizzo (anche senza accenti). Un clic su una riga apre un nuovo messaggio con quell'indirizzo in A. Esc svuota la ricerca, un secondo Esc chiude il pannello; aprire Chat chiude i Contatti e viceversa. Con un account non collegato il pannello offre "Connect contacts" e dopo il consenso compare l'elenco. VoiceOver legge ogni riga come pulsante "nome, indirizzo".

## CHANGELOG.md: Unreleased

- **Contacts panel.** A Contacts button in the account rail, above Chat,
  opens a panel with your saved Google contacts (starred first) and
  "Other contacts", with a search field. Clicking a contact starts a new
  message to the address. Without Google Contacts connected the panel offers
  "Connect contacts". Read-only.

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.88** | Pannello Contatti in sola lettura (K3), nessuna nuova decisione. |
