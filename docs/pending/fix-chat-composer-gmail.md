# fix/chat-composer-gmail

## docs/piano-sviluppo.md: Stato

| — | `fix/chat-composer-gmail` | — | Livello basso rischio (solo UI): pannello Chat come la Chat di Gmail (DEC-118, DEC-141, DEC-150, DEC-151, DEC-153). Barra di scrittura: campo con dentro Formattazione, Emoji e Carica (`tray.and.arrow.up`), e fuori, a destra, il pulsante Invia diviso (segmento con la freccia in giù per l’invio programmato, poi la freccia di invio, entrambi con lo stesso sfondo chiaro del campo, grigi senza nulla da inviare), tutto sulla stessa riga; sotto il puntatore ogni pulsante prende uno sfondo tondo tinto (già con tooltip). Messaggio: riga evidenziata al passaggio del puntatore, e lo stesso sfondo tondo sui pulsanti della barra flottante (reazioni rapide, aggiungi reazione, Rispondi, ⋮ con Copia, Modifica, Elimina). Intestazione della conversazione: titolo, pulsante (i) con un popover (tipo, numero di membri, cronologia attiva o no) e «Open in Google Chat» come pulsante icona; tolta la riga «Space · N members». La nota «Updated hh:mm» resta solo quando la sincronizzazione è vecchia. Test UI: ordine della barra e intestazione. Prove manuali: C-237. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-237** Chat come Gmail (branch `fix/chat-composer-gmail`), sul Mac del proprietario con un account reale: apri una conversazione. La barra di scrittura ha il campo con dentro Formattazione, Emoji e Carica; fuori dal campo, a destra, il pulsante Invia diviso (freccia in giù = invio programmato, poi freccia di invio, stesso sfondo chiaro, grigi senza nulla da inviare); tutto centrato sulla stessa riga; ogni icona prende uno sfondo tondo azzurro chiaro al passaggio del puntatore e mostra un tooltip. Passando su un messaggio la riga si evidenzia e compare la barra flottante (reazioni, aggiungi reazione, Rispondi, ⋮ con Modifica ed Elimina per i propri messaggi); i suoi pulsanti hanno lo stesso sfondo tondo. L’intestazione mostra back, titolo, (i) (popover con tipo, membri e cronologia), «Open in Google Chat», espandi e chiudi, con tooltip; nessuna riga «Space · N members» e nessuna nota «Updated» quando la sincronizzazione è aggiornata; con la sincronizzazione ferma o offline la nota resta leggibile e non si sovrappone a nessuna linea.

## CHANGELOG.md: Unreleased

- **Chat looks like Gmail's Chat.** The compose bar puts the text field first with
  Formatting, Emoji and Upload inside it, and a split Send button (schedule
  caret, then the arrow) outside it to the right, on one
  line, with one icon size and a round tinted background under the pointer.
  A message highlights its row under the pointer, and the floating toolbar's
  buttons get the same round hover. The conversation header has an (i) button that opens the type, member
  count and history setting, and "Open in Google Chat" as an icon button; the
  separate "Space · N members" row is gone.

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **1.03** | Nessuna nuova DEC: la barra di scrittura e l'intestazione della Chat seguono la Chat di Gmail (ordine dei pulsanti, sfondo tondo al passaggio, riga evidenziata, «Open in Google Chat» nell'intestazione); precisa DEC-141, DEC-150 e DEC-151 nella presentazione. |
