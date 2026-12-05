# fix/reactions-from-own-alias

## docs/piano-sviluppo.md: Stato

| — | `fix/reactions-from-own-alias` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): reaction ammesse sui messaggi inviati da un alias dell'account, come Gmail web (DEC-140, corregge DEC-139). Tolto il blocco "You can't react to messages sent from one of your aliases"; il messaggio da un alias conta come proprio (niente controlli Ccn e Reply-To) e la reaction va, come Rispondi a tutti, all'alias in A più gli altri destinatari senza duplicati. Test unitari su idoneità e destinatari. Prove manuali: C-211. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-211** Reaction a un messaggio inviato da un proprio alias (branch `fix/reactions-from-own-alias`, DEC-140): su un messaggio con From un alias "Invia come" dell'account e To un altro proprio indirizzo, "Add reaction" è attivo; l'emoji scelta compare sotto il messaggio e in Gmail web la reaction ha in A l'alias e l'altro indirizzo, ciascuno una volta.

## CHANGELOG.md: Unreleased

- **React to mail sent from your aliases.** A message sent from one of your
  send-as aliases now takes a reaction, as in Gmail web; the reaction goes
  to the alias and to the message's other recipients.

## docs/registro-decisioni.md: Decisioni

| DEC-140 | **Reaction: ammessi i messaggi inviati da un alias** | Corregge DEC-139 sul limite degli alias. Prova del proprietario: su un messaggio con From un alias "Invia come" dell'account e To un altro suo indirizzo, Gmail web mostra "Add reaction" attivo e permette di reagire, mentre DreaMail lo disabilitava citando la voce "The email comes from an alias" della guida Gmail. Vale il comportamento osservato di Gmail, non la lettura della guida: il blocco è tolto. Il messaggio da un alias conta come proprio (come quello dall'indirizzo dell'account: niente controlli Ccn e Reply-To). Destinatari come Rispondi a tutti: il mittente sempre in A tranne quando è esattamente l'indirizzo dell'account, quindi l'alias in A seguito dagli altri destinatari senza duplicati; un messaggio inviato dall'account stesso va ai suoi destinatari come prima. Restano gli altri blocchi: Ccn, più di 20 destinatari, liste e gruppi, Reply-To diverso dal mittente, 20 reaction, posta cifrata o firmata (DEC-133). |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.78** | Aggiunta DEC-140 (reaction ammesse sui messaggi inviati da un alias). |
