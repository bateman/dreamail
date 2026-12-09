# compose/footer-gmail

## docs/piano-sviluppo.md: Stato

| — | `compose/footer-gmail` | — | Unito (livello standard): barra in fondo alla finestra di composizione come Gmail (punto 13 a, b, c, e, f, senza "Help me schedule"). Invia a sinistra con il ▾ che apre un menu nativo "Schedule send" (fuso orario, tre preimpostazioni con data e ora a destra, "Pick date & time"); la finestra "Pick date & time" con mese, campi data e ora sincronizzati e orari passati rifiutati; strumenti e "⋮" al centro, Elimina a destra. "⋮" raccoglie gli strumenti che non entrano e le opzioni di Gmail: Default to full screen, Plain text mode (invio solo text/plain, con l'avviso di Gmail), Print, Spell check, Label (etichette messe sul messaggio inviato, anche programmato: migrazione v101), Templates (gli snippet). "Send + archive" nelle risposte, nascosto per impostazione predefinita come Gmail, attivabile in Impostazioni → Generali. DEC-180, DEC-181, DEC-182. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-270** Barra di composizione e Schedule send come Gmail (branch `compose/footer-gmail`, DEC-181): in un nuovo messaggio Invia è all'estrema sinistra ed Elimina all'estrema destra, "⋮" dopo gli strumenti. Il ▾ accanto a Invia apre un menu (non un popup) con "Schedule send", il nome del fuso orario, "Tomorrow morning", "Tomorrow afternoon", "Monday morning" con data e ora allineate a destra, poi "Pick date & time". Una preimpostazione programma il messaggio (compare in Programmati all'ora indicata). "Pick date & time": sfondo bianco nel tema chiaro, giorni passati grigi e non cliccabili, un giorno scelto nel mese aggiorna il campo data, una data scritta nel campo sposta il mese; un'ora passata mostra "Pick a time in the future" e disattiva "Schedule send"; con un'ora futura il messaggio va in Programmati a quell'ora.
- ☐ **C-271** "⋮" More options (branch `compose/footer-gmail`, DEC-180): restringendo la finestra gli ultimi strumenti passano in cima a "⋮" nell'ordine della barra. "Default to full screen" porta il messaggio a tutta altezza e anche i nuovi messaggi si aprono così finché resta attivo. "Plain text mode" su un testo con grassetto chiede conferma, toglie la formattazione e nasconde gli strumenti di formato; il messaggio ricevuto è solo text/plain (Mostra originale). "Print" apre la stampa del messaggio in scrittura; "Spell check" apre il pannello Ortografia e grammatica sulla prima parola errata. "Label" ▸ con un'etichetta spuntata: dopo l'invio (e dopo l'invio di un messaggio programmato) il messaggio inviato ha quell'etichetta in Gmail. "Templates" ▸ inserisce uno snippet; "Save draft as snippet" lo salva.
- ☐ **C-272** Send + archive (branch `compose/footer-gmail`, DEC-182): con Impostazioni → Generali → "Send and Archive" su "Hide" (predefinito) nessun pulsante in più; su "Show", in una risposta compare "Send +" con l'icona archivio prima di Invia (che diventa contornato), mai in un nuovo messaggio o in un inoltro. Il clic invia e archivia la conversazione, che esce dalla Posta in arrivo, e la vista passa alla successiva o all'elenco come con `e`; l'avviso mostra l'annullamento dell'invio.

## CHANGELOG.md: Unreleased

- **Compose footer as in Gmail.** Send now sits at the far left and
  Discard at the far right, with the tools and a "⋮" More options menu
  between them. The arrow beside Send opens Gmail's "Schedule send" menu:
  your time zone, Tomorrow morning, Tomorrow afternoon and Monday morning
  with their dates, and "Pick date & time", a month calendar with date and
  time fields that refuses a time in the past.
- **More options in compose.** The "⋮" menu holds the tools that do not
  fit, then Default to full screen, Plain text mode (sends text only, after
  Gmail's warning that formatting will be lost), Print, Spell check, Label
  (labels put on the message once it is sent, scheduled ones included) and
  Templates (your snippets).
- **Send + archive.** Settings → General → "Send and Archive" shows Gmail's
  "Send +" button in replies: it sends the reply and archives the
  conversation. Hidden by default, as in Gmail.

## docs/registro-decisioni.md: Decisioni

| DEC-180 | **Menu "⋮" della composizione come Gmail, con le funzioni di DreaMail** | Le voci e l'ordine sono quelli di Gmail; gli strumenti che non entrano nella barra stanno in cima, nell'ordine della barra. Plain text mode resta attivo per i messaggi successivi, come in Gmail, e invia solo text/plain; la bozza salvata in Gmail conserva una parte HTML del testo già senza formattazione. Templates sono gli snippet di DreaMail, con "Save draft as snippet". Spell check apre il pannello Ortografia e grammatica di macOS sul testo invece delle sottolineature di Gmail (il controllo durante la digitazione resta nelle Impostazioni). Label applica le etichette al messaggio inviato; non sono salvate nella bozza e si perdono se la bozza si chiude e si riapre. Default to full screen vale per la finestra flottante. Motivo: il menu di Gmail senza duplicare funzioni già presenti; la bozza in Gmail non ha un campo per le etichette da applicare all'invio. |
| DEC-181 | **Schedule send: menu nativo e regole delle preimpostazioni** | Il ▾ accanto a Invia apre un menu nativo (richiesta del proprietario) invece della scheda di Gmail, senza la ×. Le preimpostazioni sono quelle osservate in Gmail web (domani 8:00, domani 13:00, lunedì 8:00): Google non documenta quando cambiano; una riga con la stessa ora di una precedente si toglie (di domenica "Monday morning" coincide con "Tomorrow morning"). "Pick date & time" parte da adesso al minuto, accetta il minuto corrente e rifiuta quelli passati con un messaggio. La finestra a linguaggio naturale precedente resta per Chat e per Posticipa. Motivo: comportamento di Gmail dove è noto, scelte esplicite dove non è documentato. |
| DEC-182 | **Send + archive: annullare l'invio non riporta la conversazione in arrivo** | Il clic mette in coda l'invio e archivia subito la conversazione come `e` (avanzamento compreso); l'avviso mostra "Annulla" dell'invio, che riapre il messaggio ma lascia la conversazione archiviata. Nella demo l'invio è disattivato e non si archivia nulla; se nel frattempo si è passati a un'altra cartella, la conversazione non è nell'elenco mostrato e un avviso chiede di archiviarla da lì. Con firma o cifratura OpenPGP l'archiviazione avviene dopo che il messaggio è pronto. Motivo: un solo annullamento visibile, quello dell'invio, come Gmail mostra "Message sent". |

## docs/registro-decisioni.md: Versioni

| 2026-12-09 | **1.15** | Aggiunte DEC-180 (menu "⋮" della composizione), DEC-181 (menu Schedule send e Pick date & time), DEC-182 (Send + archive). |
