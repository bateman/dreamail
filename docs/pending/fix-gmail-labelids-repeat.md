# fix/gmail-labelids-repeat

## docs/piano-sviluppo.md: Stato

| — | `fix/gmail-labelids-repeat` | — | Unito (livello standard): caricare la posta più vecchia in Social e Promozioni non dà più "Gmail API error 400 (invalidArgument): Invalid label: INBOX,CATEGORY_SOCIAL": `GmailClient` passa la query come elenco di `URLQueryItem` e più etichette vanno a Gmail come chiave ripetuta (`labelIds=INBOX&labelIds=CATEGORY_SOCIAL`), non unite da una virgola. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-247** Posta più vecchia in Social e Promozioni (branch `fix/gmail-labelids-repeat`): su un account Gmail reale con le categorie attive apri Social e scorri in fondo all'elenco fino a caricare la posta più vecchia: arrivano conversazioni più vecchie e nessun banner "Gmail API error 400 … Invalid label". Ripeti in Promozioni.

## CHANGELOG.md: Unreleased

- **Fixed: older mail in Social and Promotions.** Loading older mail in
  those views failed with "Gmail API error 400 (invalidArgument): Invalid
  label: INBOX,CATEGORY_SOCIAL": several labels now reach Gmail as a
  repeated `labelIds` parameter instead of one comma-joined value.
