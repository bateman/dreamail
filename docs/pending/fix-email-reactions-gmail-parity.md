# fix/email-reactions-gmail-parity

## docs/piano-sviluppo.md: Stato

| — | `fix/email-reactions-gmail-parity` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): reaction con emoji allineate a Gmail web dopo la prova del proprietario sul Mac (DEC-139, corregge DEC-133). Hover come Gmail (sfondo grigio rotondo) su stella, Add reaction, Rispondi, Rispondi a tutti e Altro, nessun hover sui pulsanti disabilitati che tengono il tooltip col motivo; selettore senza campo "Emoji": dopo le reaction rapide un "+" rotondo apre nel popover il selettore completo come Gmail (griglia per categorie con le intestazioni di Gmail e ricerca per nome; elenco `EmojiCatalog` generato da `emoji-test.txt` di Unicode 17.0 con `make emoji-catalog`) e l'emoji cliccata parte come reaction; reaction rapide fisse (la guida Gmail non documenta un ordine per uso recente); idoneità secondo la guida Gmail: bloccate solo la Ccn e i messaggi inviati da un alias, ammesse le mail indirizzate a un alias o inoltrate da un indirizzo in A/Cc; destinatari: il mittente è sempre in A tranne quando è l'account stesso, alias e indirizzi del solo account del messaggio, mittente della reaction = indirizzo a cui è arrivata la mail. Test unitari su idoneità e destinatari; test UI con screenshot (hover, "+", griglia, ricerca, emoji inviata). Prove manuali: C-209. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-209** Reaction come Gmail web (branch `fix/email-reactions-gmail-parity`, DEC-139): passando il mouse su stella, Add reaction, Rispondi e Altro compare lo sfondo grigio rotondo e il tooltip; sul pulsante disabilitato (mail in Ccn) niente sfondo ma il tooltip col motivo; nel selettore il "+" rotondo apre la griglia di tutte le emoji per categoria con la ricerca in alto (es. "pizza"), e l'emoji cliccata compare sotto il messaggio e arriva in Gmail web; reagire a una mail arrivata tramite un indirizzo che inoltra a Gmail (alias) è possibile e la reaction parte da quell'indirizzo; reagire a una mail di un'altra persona → in Gmail web la reaction ha il mittente originale in A; una mail inviata da un proprio alias ha il pulsante disabilitato col motivo. |

## CHANGELOG.md: Unreleased

- **Emoji reactions as in Gmail.** The message header's icons show Gmail's
  round grey background on hover. The reaction picker drops its text field:
  a round "+" after the quick reactions opens Gmail's full emoji picker,
  every emoji by category with a search by name, and the one you click is
  sent. Mail sent to one of your aliases, or
  forwarded to your account, now takes a reaction, as in Gmail; only Bcc
  copies and mail sent from one of your aliases do not. A reaction always
  goes to the message's sender as well, and is sent from the address the
  message reached.

## docs/registro-decisioni.md: Decisioni

| DEC-139 | **Reaction: regole e destinatari come Gmail web** | Corregge DEC-133 dopo la prova del proprietario. Fonte: guida Gmail "Reply to emails with emoji reactions" (support.google.com/mail/answer/14080429), sezione "Unable to send emoji reactions": blocca "You're in BCC" e "The email comes from an alias", non le mail indirizzate a un alias. Quindi: ammesse le mail con in A/Cc un indirizzo dell'account (proprio o alias) o un indirizzo della catena `Delivered-To` (inoltro); bloccata la copia in Ccn (nessuno di questi in A/Cc) e la mail inviata da un alias dell'account (non dal suo indirizzo Gmail). Destinatari: come Rispondi a tutti, con i soli indirizzi dell'account del messaggio come "propri" (un altro account collegato è un'altra persona); il mittente è sempre in A, tranne quando è l'account stesso (messaggio proprio: vanno ai suoi destinatari). Mittente della reaction: l'indirizzo a cui è arrivata la mail, come la risposta di Gmail. Reaction rapide: la guida non dice se Gmail le ordina per uso recente, quindi restano fisse (👍 ❤️ 🎉 😂 😮 🙏). Selettore: niente campo di testo; il "+" rotondo apre nel popover il selettore completo di Gmail, interno all'app e non quello di macOS (scartato: il suo testo va al first responder, che SwiftUI riprende alla chiusura del popover, e in CI l'emoji non arrivava): griglia per categoria con le intestazioni di Gmail (Smileys & People, Animals & Nature, Food & Drink, Activity, Travel & Places, Objects, Symbols, Flags) e ricerca per nome. Elenco statico `Sources/DreaMail/Support/EmojiCatalog+Data.swift`, generato da `scripts/gen_emoji_catalog.py` (`make emoji-catalog`) dal file `emoji-test.txt` di Unicode 17.0 (www.unicode.org/Public/17.0.0/emoji/emoji-test.txt): solo emoji fully-qualified fino a Emoji 15.1 (il minimo del formato Google, e quanto riconoscono le proprietà Unicode di Swift usate da `isSingleEmoji`), senza varianti di carnagione, nomi CLDR per la ricerca; nessuna dipendenza nuova. Il popover non prende il focus della tastiera (come già per Esc), quindi il monitor dei tasti scrive nella ricerca (`MailStore.reactionSearch`) finché la griglia è aperta e nessun campo è in modifica: è probabilmente anche il motivo per cui il vecchio campo "Emoji" non accettava testo. Hover: sfondo grigio rotondo sulle icone dell'intestazione, non sui pulsanti disabilitati. |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.77** | Aggiunta DEC-139 (reaction: regole e destinatari come Gmail web). |
