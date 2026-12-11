# ui/link-hover-host

## docs/piano-sviluppo.md: Stato

| — | `ui/link-hover-host` | — | Unito (livello basso rischio): pillola in basso a sinistra del pannello di lettura con la destinazione reale del link sotto il puntatore (#401). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-313** Passando il puntatore su un link nel corpo di un messaggio compare in basso a sinistra una pillola con l'host in grassetto e il resto dell'URL attenuato; sparisce quando il puntatore esce dal link (branch `ui/link-hover-host`).
- ☐ **C-314** Link `https://banca.example@evil.example/`: la pillola mostra `evil.example`; link `mailto:`: mostra l'indirizzo; host con alfabeti misti: mostrato in punycode (branch `ui/link-hover-host`).

## CHANGELOG.md: Unreleased

- **Link destination on hover.** Hovering a link in a message shows a pill
  at the bottom left of the reading pane with the real host in bold and the
  rest of the address dimmed, as the status bar of a browser under Gmail
  web. User info tricks show the real host, look-alike hosts show in
  punycode, and `mailto:` shows the address.
