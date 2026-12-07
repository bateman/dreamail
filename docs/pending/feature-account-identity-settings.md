# feature/account-identity-settings

## docs/piano-sviluppo.md: Stato

| — | `feature/account-identity-settings` | — | Unito (livello a basso rischio): etichetta, nome "Send as" e colore dell'account si modificano in Impostazioni → Account, in cima al riquadro dell'account, e si applicano subito; il menu contestuale dell'avatar diventa "Account Settings…" e apre quel riquadro; tolta la finestra "Edit Account Labels…". |

## docs/piano-sviluppo.md: Prove

- ☐ **C-242** Identità dell'account in Impostazioni (branch `feature/account-identity-settings`): clic destro su un account nella barra → "Account Settings…" apre Impostazioni → Account sul riquadro di quell'account; cambia etichetta, nome "Send as" (Invio o fuori dal campo) e colore lì: la barra e il campo Da si aggiornano.

## CHANGELOG.md: Unreleased

- **Account label, "Send as" name and color live in Settings → Accounts.**
  They sit at the top of each account's box and apply at once (the text
  on Return or when the field loses focus). Right-clicking an account in
  the rail now offers "Account Settings…", which opens that box; the
  separate "Edit Account Labels…" sheet is gone.
