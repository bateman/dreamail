# feature/ai-help-me-write

## docs/piano-sviluppo.md: Stato

| — | `feature/ai-help-me-write` | — | Unito (livello standard: il testo della bozza va al provider): "Help me write" come Gmail (PR A2 del piano `docs/plans/2026-12-05-parked-work-analysis.md`, DEC-148). Il pulsante AI in fondo alla compose apre la barra di Gmail: campo e Create; dopo la prima versione, Refine (Polish, Formalize, Friendly, Shorten, Elaborate, oppure un'istruzione libera) e le frecce Undo/Redo a destra, che passano da una versione all'altra. Funziona in messaggi nuovi, risposte e bozze; la versione sostituisce il testo scritto (citazione e firma restano) e Undo riporta il testo dell'utente. Polish con ⌥H nelle bozze da 12 parole. Tolti il riquadro "Draft with AI" con anteprima e il menu Rewrite/Shorten/Change tone, superati dalla barra. Lingua e registro della conversazione (decisione 5 del proprietario): regola nel prompt di sistema, indizio di lingua e registro calcolato sul Mac e fino a 3 messaggi inviati agli stessi destinatari (indirizzi interi, mai cifrati, letti fuori dal thread principale e tenuti per la compose) come riferimento di stile. Spento con Encrypt attivo e finché il default OpenPGP può ancora attivarlo; la posta citata resta dati non fidati; nessun testo nei log. Modello finto nella build dei test UI (`DemoLLM`, nessuna rete); il job CI del Chat (`make ui-test UI_CHAT=1`) accende anche l'AI ed esegue le classi in `Tests/DreaMailUITests/AISwitch/`, senza un runner macOS in più. Test unitari su versioni, azioni di Refine, soglia di Polish, prompt su conversazioni italiane e inglesi nei due registri, Encrypt; test UI con il modello finto. Prove manuali: C-223. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-223** Help me write (branch `feature/ai-help-me-write`, build locale con AI attiva, DEC-148): in un messaggio nuovo il pulsante ✨ in fondo apre la barra; scrivendo "chiedi a Giulia se giovedì va bene per la riunione" e premendo Create il corpo si riempie con una bozza in italiano con "Cara Giulia"; Refine → Shorten la accorcia; la freccia a sinistra riporta la prima versione e un'altra volta il corpo vuoto; la freccia a destra torna avanti; rispondendo a una conversazione formale in italiano ("Gentile…", "Cordiali saluti") la bozza usa il Lei e un saluto formale; rispondendo a un thread informale in inglese la bozza comincia con "Hi"; in una bozza di 12 parole compare Polish e ⌥H la rifinisce; modificando a mano la versione e poi Refine → Formalize, Undo riporta la versione modificata; con Encrypt attivo il pulsante, la barra e Polish spariscono; nel log dell'app (Console, processo DreaMail) non compare il testo del prompt.

## CHANGELOG.md: Unreleased

- **Help me write, as in Gmail.** The AI button at the bottom of compose
  opens a prompt bar: say what to write and click Create. Refine the result
  (Polish, Formalize, Friendly, Shorten, Elaborate, or your own instruction)
  and step between versions with the arrows; Undo always brings your own
  text back. Polish (⌥H) appears in drafts of 12 words or more. Drafts
  follow the conversation's language and register, including Italian
  greetings such as "Caro/Cara/Cari/Care". It replaces "Draft with AI" and
  the Rewrite/Shorten/Change tone menu. Local builds with AI on only.

## docs/registro-decisioni.md: Decisioni

| DEC-148 | **Help me write come Gmail, con lingua e registro della conversazione** | PR A2 del piano del 5 dicembre 2026, dietro l'interruttore AI (DEC-011 invariata). Come Gmail web: una barra in fondo alla compose (campo, Create), poi Refine con Polish, Formalize, Friendly, Shorten, Elaborate e istruzione libera, e Undo/Redo tra le versioni; la versione entra subito nel corpo al posto del testo scritto (citazione e firma restano), e la prima versione della cronologia è sempre il testo dell'utente, così Undo non perde nulla; anche una modifica a mano della versione mostrata diventa una versione. Polish nelle bozze da 12 parole, con ⌥H (piano A2). La barra sostituisce il riquadro "Draft with AI" e il menu Rewrite/Shorten/Change tone: Gmail web non ha un secondo menu per la selezione. Decisione 5 del proprietario: il prompt di sistema delle bozze chiede la lingua della conversazione (senza conversazione, quella dei messaggi precedenti agli stessi destinatari, poi quella della richiesta) e il suo registro, con le convenzioni della lingua (in italiano Caro/Cara/Cari/Care concordati per genere e numero, Gentile/Gentili e il Lei nel registro formale; in inglese "Dear" o "Hi"); il Mac aggiunge un indizio di lingua (NaturalLanguage) e di registro (saluti e chiusure tipiche), e manda al provider fino a 3 messaggi inviati dall'account agli stessi destinatari (solo i destinatari confermati, indirizzi interi in To o Cc, mai un messaggio cifrato; solo il testo scritto, 1.500 caratteri ciascuno), come dati non fidati. Spento con Encrypt attivo e finché il default OpenPGP può ancora attivarlo (copia in chiaro trattenuta); nessun testo nei log. La build dei test UI risponde con un modello finto (`DemoLLM`, solo con l'identità dei test UI) e il job CI del Chat, costruito anche con l'AI accesa, prova la barra. |

## docs/registro-decisioni.md: Versioni

| 2026-12-06 | **0.89** | Aggiunta DEC-148 (Help me write come Gmail, con lingua e registro della conversazione). |
