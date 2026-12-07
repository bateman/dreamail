# fix/settings-ai-cleanup

## docs/piano-sviluppo.md: Stato

| — | `fix/settings-ai-cleanup` | — | Unito (livello standard): Impostazioni → AI ripulite. La chiave di un fornitore gestito in "API keys" ha un solo posto: "Edit" del provider non la chiede più ("Key saved in Keychain. Change it under API keys."); un provider OpenAI-compatibile personalizzato tiene il campo, che dice che la chiave è salvata e che vuoto la conserva. Tolti "Model prices" e ogni stima in dollari (Uso, Ask AI): restano i token per attività; rimosso `LLMPricing` e la chiave salvata `llm.prices` (DEC-166). Nuovo interruttore "Use Ollama (local models)" (DEC-167): spento non parte nessuna richiesta verso l'URL di Ollama, la riga "Ollama (local)" sparisce da Model providers e da ogni menu dei modelli e nessuna attività ripiega su Ollama; la sezione Ollama si riduce all'interruttore e l'ordinamento automatico dice che serve un modello locale. MCP: la porta si vede una volta sola. "Add provider" non crea una seconda riga per un fornitore che ne ha già una: scegliendo il suo preset (es. Anthropic, OpenAI) si apre la riga esistente; i provider OpenAI-compatibili personalizzati restano come prima. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-250** Impostazioni → AI ripulite (branch `fix/settings-ai-cleanup`, DEC-166, DEC-167), con l'app vera e una chiave salvata in "API keys": (1) Model providers → Edit sulla riga di quel fornitore: nessun campo "API key", la riga dice "Key saved in Keychain. Change it under API keys."; Save non chiede la chiave e Ask AI risponde ancora. Su un provider personalizzato (es. Groq) il campo c'è e dice "Key saved · leave empty to keep it"; Save con il campo vuoto e Ask AI funziona ancora. (2) Nessuna sezione "Model prices"; Usage (30 days) mostra solo i token per attività, senza "$"; anche le risposte di Ask AI mostrano solo i token. (3) Con Ollama installato e una attività su Ollama, dopo l'aggiornamento "Use Ollama (local models)" è acceso e tutto funziona come prima. Spegnilo: la sezione Ollama mostra solo l'interruttore, "Ollama (local)" sparisce da Model providers, da Model per task e dal menu modelli di Ask AI; le attività vanno sul provider con chiave; con l'ordinamento automatico acceso compare "Auto-sort needs a local model…". Con Ollama in ascolto, `sudo tcpdump -i lo0 port 11434` non mostra traffico mentre usi Ask AI, Settings e la sincronizzazione. Riaccendilo: le attività tornano su Ollama. Su un Mac senza Ollama, alla prima apertura l'interruttore è spento. (4) MCP: la riga Port mostra il numero una sola volta. (5) Model providers → Add provider: il preset parte da un fornitore senza riga; scegliendo il preset di un fornitore che ha già la riga (es. Anthropic con la chiave salvata) si apre "Edit provider" su quella riga e la lista non ha righe doppie; Groq o un endpoint personalizzato si aggiungono come prima.

## CHANGELOG.md: Unreleased

- **Settings → AI, cleaned up.** A vendor's API key has one place: the
  provider's Edit sheet no longer asks for a key that "API keys" already
  saved ("Key saved in Keychain. Change it under API keys."); a custom
  OpenAI-compatible provider keeps its key field, which says a key is saved
  and that leaving it empty keeps it. "Model prices" and every dollar
  estimate are gone: Usage and Ask AI show token counts only, and your
  provider's console shows the real cost. A new "Use Ollama (local models)"
  switch: off, DreaMail sends nothing to the Ollama URL, the built-in
  "Ollama (local)" row leaves Model providers and every model menu, and no
  task falls back to it. It starts on when Ollama already answers or a task
  is already assigned to it, off otherwise. The MCP port shows its number
  once. "Add provider" no longer makes a second row for a vendor that
  already has one: picking its preset opens the existing row.

## docs/registro-decisioni.md: Decisioni

| DEC-166 | **Niente costi in dollari per i modelli: solo token** | Su decisione del proprietario. La tabella dei prezzi scritta a mano (`LLMPricing`, Impostazioni → AI → "Model prices") invecchia a ogni listino e dava stime sbagliate; il costo vero si legge nella console del fornitore (per Anthropic la console Anthropic). Si tolgono l'editor dei prezzi, le stime in dollari in Uso (30 giorni) e nelle etichette di Ask AI; restano i conteggi di token per attività. La chiave salvata `llm.prices` si cancella all'avvio. |
| DEC-167 | **Interruttore "Use Ollama (local models)"; spento, nessuna richiesta a Ollama** | Precisa la regola di DEC-162 "Ollama solo quando nessun provider ospitato è collegato": vale solo con l'interruttore acceso. Spento: nessuna richiesta verso l'URL di Ollama (elenco modelli, capacità, chat, scaricamento), la riga "Ollama (local)" non compare tra i provider né nei menu dei modelli, e un'attività assegnata a Ollama o senza assegnazione va sul primo provider ospitato collegato (la scelta salvata resta, e torna valida riaccendendo). Valore iniziale, deciso una volta: acceso se un'attività è già assegnata a Ollama o se Ollama risponde a /api/tags, spento altrimenti, così chi usa Ollama non perde nulla e chi non lo ha non manda richieste a vuoto. Con le funzioni AI disattivate nella build non si decide nulla. L'ordinamento automatico e i riassunti sul Mac richiedono un modello locale: con Ollama spento le impostazioni lo dicono. |

## docs/registro-decisioni.md: Versioni

| 2026-12-07 | **1.10** | Aggiunte DEC-166 (niente costi in dollari, solo token) e DEC-167 (interruttore "Use Ollama"; precisa DEC-162). |
