# feature/email-reactions

## docs/piano-sviluppo.md: Stato

| — | `feature/email-reactions` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): reaction con emoji compatibili con Gmail (DEC-133). Formato verificato sulla guida Google (parte `text/vnd.google.email-reaction+json` tra text/plain e text/html, `version` intero 1, una sola emoji UTS #51, `In-Reply-To` con un solo Message-ID). Ricezione: lettura rigorosa del JSON (`EmailReaction`, 1 KB al massimo, un solo grapheme cluster di soli caratteri emoji, mai HTML, nessun log), colonne `reactionEmoji`/`reactionTo` (migrazione v88); nel pannello le reaction escono dalla conversazione e compaiono sotto il messaggio come chip per emoji con conteggio e nomi al passaggio del mouse; elenco e notifiche non cambiano. Invio: pulsante "Add reaction" tra stella e Rispondi, selettore con le reaction rapide e "More emoji…" (selettore di sistema), Undo per la durata di Undo send, poi invio via API come risposta a tutti nella conversazione. Pulsante disabilitato con spiegazione nel tooltip nei casi di Google e sui messaggi OpenPGP. Test unitari su parsing, costruzione MIME, raggruppamento, limiti, riga dell'elenco e payload del pannello; test UI sui dati demo (t7, t10). Prove manuali: C-208. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-208** Reaction con emoji come Gmail (branch `feature/email-reactions`, DEC-133): da Gmail web reagire a un messaggio ricevuto in DreaMail → in DreaMail l'emoji compare sotto quel messaggio, con conteggio e nome al passaggio del mouse, senza un messaggio in più, e la conversazione non sale in cima né torna non letta né notifica; da DreaMail reagire con 👍 e con un'emoji del selettore di sistema → in Gmail web la reaction compare sotto il messaggio (verifica che l'API di Gmail conservi la parte della reaction); Undo entro 10 s → nulla parte; pulsante disabilitato con tooltip su una mail in Ccn, da una mailing list, con Reply-To diverso, firmata o cifrata OpenPGP. |

## CHANGELOG.md: Unreleased

- **Emoji reactions, compatible with Gmail.** A reaction sent from Gmail now
  shows under the message it answers, grouped by emoji with a count; hover a
  chip to see who reacted. Reaction messages no longer show as messages, and
  they change neither the conversation's place, snippet nor read state. The
  new smiley button between the star and Reply adds one, from the quick
  reactions or the system's emoji picker, with Undo while Undo send lasts.
  As in Gmail, it is disabled (the tooltip says why) for mailing lists, more
  than 20 recipients, Bcc, a different Reply-To and after 20 reactions; also
  on OpenPGP-encrypted or signed mail.

## docs/registro-decisioni.md: Decisioni

| DEC-133 | **Reaction con emoji compatibili con Gmail** | Formato della guida Google (developers.google.com/workspace/gmail/reactions/format): risposta nella stessa conversazione con `In-Reply-To` = un solo Message-ID e una parte `text/vnd.google.email-reaction+json` `{"emoji":"…","version":1}` tra text/plain e text/html di riserva. Ricezione: il JSON viene da terzi, quindi lettura rigorosa (1 KB, `version` intero 1, una sola emoji: un grapheme cluster fatto solo di caratteri emoji e dei loro modificatori, presentato come emoji), testo semplice mai interpretato come HTML, nessun log; reaction non valida o senza il messaggio di riferimento nella conversazione = messaggio normale, come Gmail. Le reaction già sincronizzate restano messaggi finché non vengono riscaricate per intero (nessun riscaricamento di massa: decisione del proprietario). Elenco e notifiche: la documentazione Google non ne parla; decisione del proprietario: una reaction non cambia anteprima, data, conteggio dei messaggi, stato letto né posizione della conversazione e non genera notifiche. Invio: pulsante tra stella e Rispondi, reaction rapide 👍 ❤️ 🎉 😂 😮 🙏 e selettore di sistema; risposta a tutti come Reply all, oggetto "Re:", via API Gmail; Undo per la durata di Undo send (10 s), poi non si toglie (Gmail: solo Undo); una sola reaction per emoji per persona. Disabilitata, con il motivo nel tooltip, nei casi di Google (mailing list o gruppo, oltre 20 destinatari in A+Cc, utente in Ccn, destinato a un alias, Reply-To diverso dal mittente, oltre 20 reaction dell'utente allo stesso messaggio) e sui messaggi cifrati o firmati OpenPGP (scelta del proprietario). Sui propri messaggi valgono solo i limiti che non riguardano l'utente come destinatario. |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.75** | Aggiunta DEC-133 (reaction con emoji compatibili con Gmail). |
