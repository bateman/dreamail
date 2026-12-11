# feat/greeting-language-tone

## docs/piano-sviluppo.md: Stato

| — | `feat/greeting-language-tone` | — | In corso (livello low risk): il fantasma del saluto segue la lingua (italiano, inglese) e il tono della conversazione; interruttore "Greeting suggestions" (DEC-208). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-333** Saluto in italiano (branch `feat/greeting-language-tone`, DEC-208): rispondere a una mail in italiano informale ("Ciao Marco, …"): il fantasma è "Ciao Marco, "; Tab lo inserisce; digitando "Ci" completa "Ciao Marco, ", "Bu" completa "Buongiorno Marco, ".
- ☐ **C-334** Saluto formale (branch `feat/greeting-language-tone`, DEC-208): rispondere a una mail che inizia con "Gentile …" o chiude con "Cordiali saluti": il fantasma è "Gentile Nome Cognome, " (nome intero se noto); "Ge" lo completa. Una mail in inglese dà ancora "Hi/Hey/Hello Nome, "; una in altra lingua, inglese.
- ☐ **C-335** Interruttore (branch `feat/greeting-language-tone`, DEC-208): Settings → Compose → "Greeting suggestions" spento: nessun fantasma e Tab non inserisce il saluto in una risposta; acceso (predefinito), torna. Vale anche senza funzioni AI.

## CHANGELOG.md: Unreleased

- **Greeting in the conversation's language and tone.** In a reply, the grey
  greeting is now Italian when the message you answer is Italian ("Ciao Anna, ",
  or "Gentile Anna Bianchi, " when it is formal: "Gentile", "Buongiorno",
  "Cordiali saluti"…), English otherwise. A new Settings switch, "Greeting
  suggestions", turns it off.

## docs/registro-decisioni.md: Decisioni

| DEC-208 | **Saluto suggerito: lingua, tono e interruttore** | Il fantasma del saluto in una risposta (Tab) segue la lingua del messaggio a cui si risponde, rilevata con `NLLanguageRecognizer` sui primi 800 caratteri: italiano → aperture italiane, qualunque altra lingua o testo vuoto → inglese come prima (Hi/Hey/Hello). Italiano neutro e informale: "Ciao <nome>, " (non "Buongiorno": sbagliato dopo mezzogiorno), poi Buongiorno e Gentile; formale: "Gentile <Nome Cognome>, " (nome intero se noto, il solo nome suona male in un saluto formale), poi "Buongiorno <Nome Cognome>, ". Inglese invariato (formale: Hello). Tono italiano: aperture "Gentile/Egregio/Spett./Illustre/Buongiorno/Buonasera" e chiusure "Cordiali/Distinti saluti", "La ringrazio" valgono formale; "Ciao/Ehi", "ahah" informale. Ogni apertura della lingua resta in ogni tono, così "Ge" e "Ci" completano comunque. Interruttore: Gmail lega il saluto a Smart Compose, ma qui "Writing suggestions" richiede l'AI e il saluto funziona senza; quindi impostazione propria, "Greeting suggestions" (Settings → Compose, attiva come prima, chiave `compose.greetingSuggestions`). Altre lingue: solo inglese, da estendere con nuove aperture in `GreetingAutocomplete.openers`. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.29** | Aggiunta DEC-208: saluto suggerito nella lingua e nel tono della conversazione (italiano, inglese), con interruttore. |
