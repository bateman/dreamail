# feature/gmail-importance-markers

## docs/piano-sviluppo.md: Stato

| — | `feature/gmail-importance-markers` | — | Unito (livello standard): marcatore di importanza come Gmail al posto del chip "Important"; indicatori di livello personale (DEC-170). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-259** Marcatori di importanza (branch `feature/gmail-importance-markers`, DEC-170): nell'elenco, dopo la stella, un tag grigio vuoto (non importante) o blu pieno (importante); un clic lo inverte, con tooltip come Gmail. Nel riquadro di lettura il marcatore sta accanto all'oggetto e non c'è più il chip "Important". Impostazioni → Aspetto: i due interruttori; con gli indicatori attivi, › (a te e ad altri) e » (solo a te), blu se importante. Chiaro/scuro, densità comoda e compatta.

## CHANGELOG.md: Unreleased

- **Importance markers as in Gmail.** A tag after the star in the list
  (grey outline: not important, blue: important) toggles Important with a
  click; the reading pane shows it by the subject and no longer shows an
  "Important" chip. Settings → Appearance: "Show importance markers" (on) and
  "Show personal level indicators" (off): › for mail sent to you and others,
  » for mail sent only to you.

## docs/registro-decisioni.md: Decisioni

| DEC-170 | **Marcatori di importanza e indicatori di livello personale, come Gmail** | Il marcatore (tag) segue la stella nell'elenco e sta accanto all'oggetto nella lettura; sostituisce il chip "Important". Predefiniti di Gmail: marcatori attivi, indicatori spenti (due interruttori in Impostazioni → Aspetto, a differenza di Gmail non nelle impostazioni generali). Il livello (›, », nessuno) si calcola dal messaggio ricevuto più recente: solo tu in A/Cc = », tu e altri = ›, lista (List-Unsubscribe presente, al posto di List-Id che l'archivio non conserva) o tu non destinatario = nessuno; alias di invio non riconosciuti. Colore: blu; il Gmail web osservato (2026) mostra il marcatore blu, la pagina di aiuto dice ancora giallo; vale il comportamento osservato. Fonti: support.google.com/mail/answer/186543 e /answer/14582217. |

## docs/registro-decisioni.md: Versioni

| 2026-12-08 | **1.13** | Aggiunta DEC-170: marcatori di importanza e indicatori di livello personale come Gmail. |
