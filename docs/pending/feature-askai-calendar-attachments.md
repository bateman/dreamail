# feature/askai-calendar-attachments

## docs/piano-sviluppo.md: Stato

| — | `feature/askai-calendar-attachments` | — | Unito (livello standard): Ask AI crea eventi in Google Calendar dopo la conferma dell'utente su una scheda, controlla la disponibilità (libero/occupato) e legge il testo degli allegati di una conversazione (PDF, testo, HTML), con limiti di dimensione. DEC-171, DEC-172. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-260** Ask AI e Calendario (branch `feature/askai-calendar-attachments`, DEC-171): con un account collegato a Google Calendar chiedi ad Ask AI "crea un evento domani alle 10 nel calendario Uniba". Compare la scheda con titolo, giorno, orario, fuso, calendario e account; finché non premi "Add to calendar" nel calendario non c'è nulla; "Don't allow" non scrive nulla; dopo la conferma l'evento è nel pannello Calendario e in Google Calendar. Con invitati la scheda avvisa che Google manda loro l'invito. Chiedi "sono libero giovedì pomeriggio?": risponde con gli orari occupati. Senza Calendario collegato, Ask AI dice che serve collegarlo in Settings → Accounts.
- ☐ **C-261** Ask AI legge gli allegati (branch `feature/askai-calendar-attachments`, DEC-172): apri una mail con un PDF che contiene data e luogo e chiedi ad Ask AI dove e quando; risponde leggendo il PDF. Un'immagine o un .docx risultano saltati; l'avviso del fornitore ospitato dice "mail and attachment text".

## CHANGELOG.md: Unreleased

- **Ask AI adds events to Google Calendar.** As Gemini in Gmail: ask for an
  event and Ask AI proposes it on a card (title, time, time zone, calendar,
  place, guests); nothing is written until you click "Add to calendar". It
  can also check when you are busy. Needs the Calendar connection with the
  events permission; otherwise Ask AI says what is missing.
- **Ask AI reads attachments.** It can read the text of a conversation's PDF,
  plain-text and HTML attachments (up to 10 files, 10 MB and 30 pages each),
  so a time or place that is only in the attached PDF is found. Images and
  Office files are skipped. The hosted-model notice now says it sends mail
  and attachment text.

## docs/registro-decisioni.md: Decisioni

| DEC-171 | **Ask AI crea eventi nel Calendario solo dopo la conferma dell'utente** | Come Gemini in Gmail, Ask AI può proporre un evento (`create_calendar_event`: titolo, inizio e fine o giornata intera, fuso IANA, se manca quello del Mac come per i nuovi eventi del pannello, calendario scelto per nome tra quelli scrivibili dell'account, luogo, descrizione, invitati) e leggere libero/occupato (`check_calendar_availability`, al massimo 31 giorni, solo i calendari mostrati nel pannello, senza dettagli degli eventi). La scrittura passa dalla scheda di conferma, come `send_draft`: il modello propone, l'utente vede l'evento (con gli indirizzi degli invitati, e quelli fuori dalla conversazione aperta segnalati; titolo e luogo su una riga sola) e preme "Add to calendar"; senza quel clic nulla va a Google. L'evento si scrive con lo stesso percorso del pannello Calendario (`panelCreate`, invito agli invitati come in Google Calendar). Strumenti solo di Ask AI, non del server MCP; offerti solo con l'interruttore Calendar e un account con il permesso giusto, altrimenti il prompt di sistema dice al modello perché mancano. Niente ripetizioni né Meet dagli strumenti. |
| DEC-172 | **Ask AI legge il testo degli allegati, con limiti** | Strumento `get_thread_attachments` (solo Ask AI): testo di PDF (PDFKit, al massimo 30 pagine), testo semplice e HTML (tag tolti) degli allegati di una conversazione, scaricati con lo stesso percorso di Apri e Quick Look; al massimo 10 file per chiamata, 10 MB per file, 20.000 caratteri per file e 40.000 in tutto. Immagini (niente OCR), .docx e altri formati sono elencati come saltati. Il testo è contenuto non fidato come la posta (racchiuso nei tag `untrusted-mail`) e con un fornitore ospitato esce dal Mac come la posta: l'avviso dice "This chat sends mail and attachment text to …". |

## docs/registro-decisioni.md: Versioni

| 2026-12-08 | **1.14** | Aggiunte DEC-171 (Ask AI crea eventi nel Calendario dopo conferma) e DEC-172 (Ask AI legge il testo degli allegati). |
