# fix/chat-chips-overflow

## docs/piano-sviluppo.md: Stato

| — | `fix/chat-chips-overflow` | — | Unito (livello a basso rischio): nel pannello Chat il pulsante di caricamento e la freccia accanto a Invia fanno subito la loro azione (selettore file, "Schedule send") invece di aprire un menu con una sola voce; la riga dei filtri sopra l'elenco non si taglia più quando la colonna è stretta: i chip che non entrano passano in un menu "…" in fondo alla riga (Categories e i filtri attivi restano per ultimi, "+ Filter" per primo) e le voci fanno ciò che fanno i chip. Test unitari della divisione e test UI a colonna stretta. Prove manuali: C-247. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-247** Chat e filtri (branch `fix/chat-chips-overflow`): nel pannello Chat, "Upload from computer" (graffetta/vassoio) apre subito il selettore file e la freccia accanto a Invia apre "Schedule send" (spenta a campo vuoto). Restringi la colonna dell'elenco: la riga dei filtri mostra "…" invece di tagliare i chip, e il menu contiene i chip nascosti, "+ Filter" compreso; ogni voce fa ciò che fa il chip (Is unread e Show archived si accendono, Labels e Categories aprono la scelta, "Remove …" toglie il filtro attivo); allargando la colonna i chip tornano.

## CHANGELOG.md: Unreleased

- **Chat: Upload and Schedule send in one click.** The upload button and the
  caret beside Send no longer open a menu with a single item: Upload opens the
  file picker, the caret opens Schedule send.
- **Filter row: "…" when the list is narrow.** The chips above the thread list
  that do not fit move into a "…" menu at the end of the row ("+ Filter"
  first; Categories and the active filters stay longest), instead of being cut.
