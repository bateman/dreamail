# feat/drive-insert-files

## docs/piano-sviluppo.md: Stato

| — | `feat/drive-insert-files` | — | Unito (livello standard): "Insert files using Drive" in compose, controllo dell'accesso dei destinatari all'invio e file oltre 25 MB come link Drive, come Gmail web (DEC-210). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-341** Selettore Drive in compose (branch `feat/drive-insert-files`, DEC-210): il pulsante Drive dopo Link apre "Insert files using Google Drive" con Recent (raggruppato Today / Yesterday / …), My Drive (si entra nelle cartelle), Shared with me e Upload; vista a griglia con le anteprime dei file e vista a elenco; la ricerca trova per testo e un indirizzo Drive incollato mostra quel file; il filtro per tipo funziona.
- ☐ **C-342** Inserisci come link e come allegato (branch `feat/drive-insert-files`): più file selezionati (bordo blu) con "Drive link" diventano link nel corpo, uno per riga, che si aprono in Drive; con "Attachment" un PDF diventa un allegato; per Docs/Sheets/Slides "Attachment" non è disponibile.
- ☐ **C-343** Accesso all'invio (branch `feat/drive-insert-files`): con un link a un file privato e un destinatario senza accesso, Send mostra il dialogo con file e destinatari; "Share & send" come Viewer dà l'accesso solo a quel destinatario (verifica in Drive, nessuna e-mail di Google) e invia; "Don't give access" invia senza cambiare la condivisione; Cancel lascia il messaggio in compose. Con un file "chiunque abbia il link" Send non chiede nulla. Lo stesso per l'invio programmato.
- ☐ **C-344** File oltre 25 MB (branch `feat/drive-insert-files`): allegare o trascinare un file più grande di 25 MB lo carica in My Drive e inserisce il link al suo posto, con l'avviso "Files over 25 MB are added as Google Drive links"; i file più piccoli restano allegati.
- ☐ **C-345** Permesso Drive in compose (branch `feat/drive-insert-files`): su un account senza permesso Drive il pulsante Drive chiede "Allow Google Drive access?" prima di aprire il selettore; dopo il consenso il selettore si apre.

## CHANGELOG.md: Unreleased

- **Insert files using Google Drive, as in Gmail.** The composer has a Drive
  button: pick files from Recent, My Drive or Shared with me (or upload one),
  in a grid with previews or a list, and insert them as Drive links or as
  attachments. When you send a Drive link to someone who can't open the
  file, DreaMail asks whether to share it with them (Viewer, Commenter or
  Editor) or send without giving access. Files over 25 MB are uploaded to
  My Drive and added as links, as Gmail does.

## docs/registro-decisioni.md: Decisioni

| DEC-210 | **"Insert files using Drive" in compose e controllo dell'accesso all'invio, come Gmail** (estende DEC-209) | Come Gmail web: un pulsante Drive nella barra di compose dopo Link (Gmail lo mette dopo le emoji, che DreaMail non ha), nascondibile come gli altri. Il selettore "Insert files using Google Drive" ha la ricerca "Search in Drive or paste URL" (un indirizzo Drive o Docs incollato mostra quel file) con un filtro per tipo, le schede Recent (raggruppata per giorno), My Drive, Shared with me e Upload (carica in My Drive e inserisce il link), vista a griglia con anteprime (predefinita) o a elenco, selezione multipla e "Insert as: Drive link \| Attachment": Docs, Sheets, Slides, cartelle e file oltre 25 MB solo come link. Il link entra nel corpo come link markdown con il nome del file, una riga per file; Gmail mostra un riquadro, qui un link. Le anteprime usano il token solo verso host Google, restano in memoria. All'invio e all'invio programmato, i link Drive nel corpo (inseriti o incollati) sono controllati con permissions.list contro A, Cc e Ccn: "chiunque con il link", il dominio o l'indirizzo bastano; per chi resta senza accesso il dialogo di Gmail offre di condividere come Viewer, Commenter o Editor (permissions.create con `sendNotificationEmail=false`) o di non dare accesso; la condivisione cambia solo da quel dialogo, che avvisa quando condividere mostra i destinatari Ccn nell'elenco di accesso. Il controllo parte solo per un messaggio che si può inviare (destinatari validi, OpenPGP pronto), così nulla viene condiviso per un invio rifiutato; Send resta disattivato durante il controllo e i caricamenti Drive, e se corpo o destinatari cambiano nel frattempo il controllo si ripete. Il token va solo a host Google e un redirect verso un altro host è rifiutato. Senza permesso Drive, o se la condivisione di un file non è leggibile o il controllo fallisce, il messaggio parte senza dialogo. Un file allegato oltre 25 MB (per file, come dice la guida di Gmail) va in My Drive e diventa un link. | Il comportamento di Gmail; il controllo sui link presenti nel corpo copre anche le bozze riaperte e i link incollati senza stato da salvare. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.31** | Aggiunta DEC-210: "Insert files using Drive" in compose e controllo dell'accesso all'invio, come Gmail (estende DEC-209). |
