# fix/ui-test-stability

## docs/piano-sviluppo.md: Stato

| — | `fix/ui-test-stability` | — | Unito (livello standard): barra laterale Compact, il conteggio resta della misura della riga piccola (DEC-168): con il carattere più grande l'impaginazione di AppKit non si fermava più su uno schermo 1x e l'app si chiudeva (CI, treni 34 e 35); il test della densità controlla anche che le righe con e senza conteggio abbiano lo stesso passo. Test più precisi: il titolo nella barra degli strumenti misurato rispetto alla barra, non a una y fissa dello schermo (`ListSearchFieldUITests`); Esc sul nuovo messaggio solo quando il campo A ha la tastiera (`ComposeFooterUITests`). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-253** Barra laterale Compact (branch `fix/ui-test-stability`, DEC-168): Impostazioni → Aspetto → Sidebar density → Compact. Le righe con un conteggio (Inbox, un'etichetta con messaggi non letti) sono alte come le altre; titoli e icone restano della misura di prima, il numero è un po' più piccolo. Scorri la barra laterale fino in fondo e torna su: l'app non si blocca.

## CHANGELOG.md: Unreleased

- **Compact sidebar no longer freezes.** The unread count keeps the small
  row's size in a Compact sidebar: in a larger font it made its rows taller,
  and on a non-Retina display scrolling to the end of the sidebar froze the
  app until macOS closed it.

## docs/registro-decisioni.md: Decisioni

| DEC-168 | **Barra laterale Compact: il conteggio della misura della riga piccola** | Precisa DEC-076: in Compact titoli e icone restano della misura scelta dall'utente, il conteggio dei non letti no: prende quella della riga piccola del sistema. Con il carattere più grande il conteggio (disegnato da AppKit in una vista a vincoli sua) era più alto della riga, le righe con un conteggio crescevano di 3-4 pt e, su uno schermo 1x con la barra scorsa fino in fondo, l'impaginazione non si stabilizzava più: l'app restava bloccata e AppKit la chiudeva (CI, run 47884583396 e 47894905436; riprodotto in locale a 1x 3 volte su 3, 0 su 4 con la correzione). Una scelta che tiene anche il conteggio alla misura dell'utente andrebbe disegnata fuori dal badge di sistema. |

## docs/registro-decisioni.md: Versioni

| 2026-12-08 | **1.11** | Aggiunta DEC-168 (barra laterale Compact: il conteggio della misura della riga piccola). |
