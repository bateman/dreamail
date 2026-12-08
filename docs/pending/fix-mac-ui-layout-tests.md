# fix/mac-ui-layout-tests

## docs/piano-sviluppo.md: Stato

| — | `fix/mac-ui-layout-tests` | — | Unito: quattro test UI passavano su CI (schermo 1024 pt, macOS 27.0.1) e fallivano sul Mac (schermo più grande, macOS 27.2.1, AI e Calendario accesi). Due correzioni dell'app: con l'elenco solo, AI e Calendario accesi e la finestra al minimo, il campo di ricerca lascia posto ai pulsanti del riquadro e ai pulsanti Ask AI e Calendario della barra del titolo, che prima finivano nel menu di overflow (non quando un pannello Calendario affiancato o Ask AI chiude l'elenco prima del bordo della finestra: lì i pulsanti stanno sopra il pannello); il pulsante della barra laterale è largo 44 pt anche su macOS 27.2, che non aggiunge più 4 pt per lato ai pulsanti della barra degli strumenti. I test misurano ora ciò che vale su ogni schermo: il passo tra le righe per la densità compatta e solo le etichette visibili nella finestra (`ThreadListSectionSpacingUITests`), la larghezza reale della conversazione per il restringimento sotto il pannello Calendario (`CalendarPanelUITests`); `TopBandSeamUITests` campiona la banda fino a x=144, prima della voce successiva, che su macOS 27.2 inizia a x=148. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-263** Barra degli strumenti alla finestra minima (branch `fix/mac-ui-layout-tests`): con AI e Calendario accesi, riquadro di lettura attivo e barra laterale aperta, riduci la finestra al minimo. Il campo di ricerca si accorcia, e i pulsanti del riquadro di lettura e "Focus Conversation" restano visibili accanto a Ask AI e Calendario, senza il pulsante ">>" di overflow. Con il riquadro di lettura nascosto e una finestra larga, apri il pannello Calendario affiancato (non sovrapposto) e poi Ask AI: il campo di ricerca resta visibile, a sinistra del pannello. Il pulsante della barra laterale ha la stessa area di clic di prima (44 pt).

## CHANGELOG.md: Unreleased

- **Toolbar at the minimum window size.** With Ask AI and Calendar on, the
  search field now makes room for the reading-pane and focus buttons
  instead of pushing them into the toolbar's overflow menu. The sidebar
  button keeps its 44 pt width on macOS 27.2, which no longer pads toolbar
  buttons.
