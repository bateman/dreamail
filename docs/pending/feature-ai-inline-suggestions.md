# feature/ai-inline-suggestions

## docs/piano-sviluppo.md: Stato

| — | `feature/ai-inline-suggestions` | — | Unito (livello standard: il testo va al provider mentre si scrive): suggerimenti di scrittura in linea come Smart Compose di Gmail (PR A3 del piano `docs/plans/2026-12-05-parked-work-analysis.md`, DEC-149). Dopo una pausa di 400 ms alla fine di una parola, a fine riga, il corpo mostra in grigio dopo il cursore la continuazione proposta dal modello (poche parole, al massimo una frase); Tab o → la inseriscono come testo (un passo di annullamento), ogni altro tasto, un clic o lo spostamento del cursore la nascondono e annullano la richiesta. Una sola richiesta alla volta, la precedente annullata a ogni modifica; cache di 2 minuti per lo stesso testo; dopo un errore (429 oltre i tentativi del client, chiave mancante, Ollama spento) un minuto di pausa. Il completamento del saluto ("Hi Name,") ha la precedenza. Nuovo compito `suggest` con il suo modello in Impostazioni → AI, per difetto il modello veloce del provider delle bozze (Haiku, mini, flash; con Ollama lo stesso modello locale). Impostazione "Writing suggestions" in Impostazioni → AI, spenta per difetto. Mai con Encrypt attivo o con testo decifrato nella bozza. Lingua e registro della conversazione (decisione 5 del proprietario) con la regola, l'indizio e i messaggi precedenti di Help me write. Nessun testo nei log. Test unitari su attesa, richiesta unica e annullamento, fine parola, limite di 2.000 caratteri, impostazione spenta ed Encrypt, precedenza del saluto, cache, pausa dopo un errore, prompt su conversazioni italiane e inglesi nei due registri, modello predefinito; test UI con il modello finto (`DemoLLM`) tra le classi con l'AI accesa (`Tests/DreaMailUITests/AISwitch/`). Prove manuali: C-224. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-224** Suggerimenti di scrittura (branch `feature/ai-inline-suggestions`, build locale con AI attiva, DEC-149): in Impostazioni → AI "Writing suggestions" è spento e, senza accenderlo, scrivendo nel corpo non compare nulla; acceso, con un provider Anthropic il compito "Writing suggestions" propone Haiku; in un messaggio nuovo, scrivendo "Grazie per l'aggiornamento" e fermandosi, compare in grigio una continuazione in italiano; Tab la inserisce, → a fine riga anche, e ⌘Z la toglie; scrivendo un'altra lettera il grigio sparisce subito; rispondendo a un thread formale in italiano ("Gentile…", "Cordiali saluti") la continuazione usa il Lei, a un thread informale in inglese un tono amichevole; all'inizio di una risposta il saluto "Hi Name," compare prima del suggerimento; con Encrypt attivo non compare nulla; nel log dell'app (Console, processo DreaMail) non compare il testo scritto; nella sezione "Usage (30 days)" compare la riga "Writing suggestions".

## CHANGELOG.md: Unreleased

- **Writing suggestions, as in Gmail's Smart Compose.** Turn on Settings →
  AI → "Writing suggestions" and, when you pause at the end of a word, a
  short continuation appears in grey; Tab or → accepts it, any other key
  hides it. It follows the conversation's language and register and uses
  its own model (by default the provider's fastest one). Off by default,
  because each pause sends the text before the cursor to the model
  provider; never while Encrypt is on. Local builds with AI on only.

## docs/registro-decisioni.md: Decisioni

| DEC-149 | **Suggerimenti di scrittura come Smart Compose, spenti per difetto** | PR A3 del piano del 5 dicembre 2026, dietro l'interruttore AI (DEC-011 invariata). Come Gmail: testo grigio dopo il cursore, Tab accetta; come Gmail anche → a fine riga; ogni altro tasto lo nasconde. A differenza di Gmail (Smart Compose acceso per difetto) l'impostazione "Writing suggestions" in Impostazioni → AI è **spenta per difetto**: ogni pausa di 400 ms alla fine di una parola manda al provider scelto il testo prima del cursore (al massimo 2.000 caratteri), l'oggetto, i destinatari, in una risposta il testo scritto del messaggio a cui si risponde (al massimo 3.000 caratteri, come dati non fidati) e fino a 3 messaggi inviati dall'account agli stessi destinatari (solo il testo scritto, 1.500 caratteri ciascuno, come dati non fidati), per la lingua e il registro (decisione 5 del proprietario); chi lo accende sceglie di mandarlo. Mai con Encrypt attivo né con testo decifrato da un messaggio cifrato. Una richiesta alla volta, cache di 2 minuti, un minuto di pausa dopo un errore. Compito `suggest` separato, con il modello più veloce del provider delle bozze per difetto (costo stimato nel piano: circa 0,05 $ al giorno per 300 suggerimenti con il modello più piccolo); il consumo compare in "Usage (30 days)". Nessun testo nei log. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.90** | Aggiunta DEC-149 (suggerimenti di scrittura come Smart Compose, spenti per difetto). |
