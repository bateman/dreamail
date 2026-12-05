# feature/ai-price-editor

## docs/piano-sviluppo.md: Stato

| — | `feature/ai-price-editor` | — | Unito (livello basso rischio): editor dei prezzi in Impostazioni → AI (PR A4 del piano `docs/plans/2026-12-05-parked-work-analysis.md`). Sezione "Model prices" sotto "Usage (30 days)": un modello per riga (default, elenco e scelte per compito dei provider con chiave API; non Ollama né abbonamenti), prezzo di input e di output in dollari per milione di token, "Save" e "Reset" (torna al prezzo di serie). Valori da 0 a 1000, numeri finiti; salvati con `LLMPricing.saveOverrides`, e il riepilogo "Usage (30 days)" si ricalcola subito. Nessuna rete, nessuna chiave toccata; segue `AIFeatures.isEnabled`. Test unitari su salvataggio, reset, validazione, elenco modelli e costo. Nessun test UI: le Impostazioni → AI non sono raggiungibili nei test UI (AI spenta). Prova manuale: C-217. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-217** Editor dei prezzi (branch `feature/ai-price-editor`, build locale con AI attiva): in Impostazioni → AI, con un provider con chiave API, "Model prices" elenca i suoi modelli con i prezzi di serie; modificando "In" e premendo Save il riepilogo "Usage (30 days)" cambia di conseguenza e il prezzo resta dopo aver riaperto le Impostazioni; Save resta spento con un valore negativo, non numerico o sopra 1000; Reset riporta il prezzo di serie; senza provider con chiave la sezione dice che i modelli compaiono lì.

## CHANGELOG.md: Unreleased

- **Edit model prices.** Settings → AI has a "Model prices" section: the
  input and output price per million tokens of each model from your own API
  keys, with Reset to the shipped default. The 30-day usage summary uses
  your prices.

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.83** | Nessuna nuova decisione: editor dei prezzi dei modelli in Impostazioni → AI (PR A4). |
