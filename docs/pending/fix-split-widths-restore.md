# fix/split-widths-restore

## docs/piano-sviluppo.md: Stato

| — | `fix/split-widths-restore` | — | Unito (livello standard): le larghezze della barra laterale e dell'elenco trascinate dall'utente restano dopo un riavvio. Il salvataggio automatico di AppKit non riportava l'elenco (CI, run 48045283454: 500 pt salvati, tornava a 420 pt, il suo minimo): l'app salva ora le due larghezze e le reimposta all'apertura (`SplitDividerHolder`); non le tocca (né le salva) mentre il pannello Calendario ha spinto l'elenco, né mentre il mouse è premuto. Test `SplitColumnsRestoreUITests`, anche senza i frame di AppKit. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-257** Larghezze delle colonne (branch `fix/split-widths-restore`): trascina il bordo tra barra laterale ed elenco e quello tra elenco e riquadro di lettura, esci da DreaMail e riaprilo. Le tre colonne hanno le larghezze di prima, anche con la finestra alla misura minima. Con il pannello Calendario aperto e spinto l'elenco, riaprire non lo restringe due volte.

## CHANGELOG.md: Unreleased

- **Column widths are kept across launches.** The widths of the sidebar and
  the message list you drag are saved and set again when the app opens; the
  list used to come back at its minimum width on some screens.
