# feature/chat-reactions

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-reactions` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): reaction nel pannello Google Chat (PR B del piano `docs/plans/2026-12-05-chat-send-and-reactions.md`, DEC-142). Sotto ogni messaggio le reaction raggruppate in chip con emoji e conteggio, la propria evidenziata; un clic sul chip aggiunge o toglie la propria; al passaggio del mouse chi ha reagito ("You, Ada and 2 others"). Barra al passaggio del mouse: tre reaction rapide (le più usate su questo Mac, poi 👍 ❤️ 😂) e la faccina con "+" che apre la griglia emoji con ricerca della posta (DEC-139); un clic sulla propria reaction la toglie. Aggiornamento ottimistico, annullato con un avviso se Google rifiuta. Conteggi dal `emojiReactionSummaries` dei messaggi già letti dal polling, in cache (migrazione v90); chi ha reagito e la propria reaction da `reactions.list`, solo per i messaggi con reaction mostrati, in memoria per un minuto. Senza lo scope `chat.messages.reactions` le reaction si vedono in sola lettura (Impostazioni chiedono di ricollegare). Demo: reaction offline col trasporto finto. Test unitari su richieste, filtro, decodifica, ottimismo e annullamento, classifica delle più usate; test UI con il Chat attivo. Prove manuali: C-214. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-214** Reaction in Google Chat (branch `feature/chat-reactions`, DEC-142): con un account personale ricollegato a Chat, un messaggio con reaction fatte in Google Chat web mostra i chip con i conteggi giusti e la propria reaction evidenziata; il passaggio del mouse su un chip nomina chi ha reagito; la barra al passaggio del mouse mostra tre reaction rapide e "+"; una reaction rapida compare subito e in Google Chat web; un clic sul proprio chip la toglie anche in Google Chat web; "+" apre la griglia emoji, la ricerca trova un'emoji e il clic la aggiunge; senza rete la reaction torna com'era e compare "Couldn't add the reaction. Try again."; dopo qualche reaction le rapide sono le emoji più usate; con un account collegato senza lo scope delle reaction i chip si vedono ma non si cliccano e la barra non mostra le reaction rapide.

## CHANGELOG.md: Unreleased

- **Reactions in Google Chat.** Messages in the Chat panel show their
  reactions as chips with counts, your own highlighted; hover a chip to see
  who reacted, click it to add or remove yours. Hover a message for three
  quick reactions (your most used) and a "+" that opens the emoji picker
  with search. A reaction shows at once and goes back, with a notice, if
  Google refuses it. Accounts connected without the reactions permission
  see reactions read-only.

## docs/registro-decisioni.md: Decisioni

| DEC-142 | **Google Chat: reaction come Google Chat web, conteggi dal messaggio e chi ha reagito su richiesta** | PR B del piano del 5 dicembre 2026, sugli scope di DEC-141. I conteggi arrivano con i messaggi (`emojiReactionSummaries`, già nel polling): nessuna chiamata in più per messaggio; restano in cache (migrazione v90) con il resto del messaggio (DEC-119). Il riepilogo non dice se l'utente ha reagito: chi ha reagito e la propria reaction si leggono con `spaces.messages.reactions.list` (prima pagina, 200) solo per i messaggi con reaction mostrati nel pannello, tenuti in memoria e riletti al passaggio del mouse dopo un minuto; nomi dalla cache (membri, mittenti), chi non ha nome conta in "and N others". Aggiungere: `reactions.create` con `emoji.unicode`; togliere: `reactions.list` filtrato su `emoji.unicode` e `user.name` dell'account, poi `reactions.delete` del nome trovato. Solo emoji Unicode (le emoji personalizzate sono solo Workspace): un'emoji con virgolette o barre rovesciate non entra mai nel filtro, e i nomi di messaggio e reaction si controllano prima di finire in un percorso. Aggiornamento ottimistico, annullato con un avviso; un 429 mette in pausa l'account con il backoff della lettura. Reaction rapide: le tre più usate su questo Mac (conteggi per emoji nelle preferenze, nessun testo né destinatario), poi 👍 ❤️ 😂. Picker: la griglia emoji della posta (DEC-139). Senza `chat.messages.reactions` le reaction sono in sola lettura, senza avviso nel pannello (solo Impostazioni, DEC-141). Nulla di Chat va ai log, all'AI o alla ricerca (DEC-121). |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.80** | Aggiunta DEC-142 (Google Chat: reaction). |
