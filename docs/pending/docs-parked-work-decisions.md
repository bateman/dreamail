# docs/parked-work-decisions

## docs/registro-decisioni.md: Decisioni

| DEC-134 | **Chat: immagini, file, foto dei mittenti e anteprime dei link** (modifica DEC-121) | Decisione del proprietario (5 dicembre 2026): sì a immagini e file dall'API di Google, sì alle foto dei mittenti, sì alle anteprime dei link web scaricate dal Mac. Il resto di DEC-121 resta. Analisi in `docs/plans/2026-12-05-parked-work-analysis.md`. |
| DEC-135 | **AI nelle build distribuite: non deciso** (precisa DEC-011) | Non si decide ora: l'app è ancora per uso interno, lontana dalla distribuzione. DEC-011 resta com'è. |
| DEC-136 | **Contatti: `contacts.readonly` e `contacts.other.readonly`** | Sì ai due permessi, con un consenso separato per ogni account. I contatti restano fuori da AI e MCP. |
| DEC-137 | **`directory.readonly`: no** | Il permesso della directory dell'organizzazione non si chiede. |
| DEC-138 | **Suggerimenti e riscritture AI: lingua e registro della conversazione** | Decisione del proprietario (5 dicembre 2026): scrivono nella lingua del thread (es. in italiano "Caro/Cara/Cari/Care" con genere e numero giusti, in inglese "Dear") e ne seguono il tono, più amichevole o più formale, dal thread e dai messaggi passati del proprietario agli stessi destinatari. Vale per Help me write, i suggerimenti in linea e Rewrite/Shorten/Tone; servono test su thread italiani e inglesi in entrambi i registri. |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.76** | Aggiunte DEC-134–DEC-138 (decisioni del proprietario sul lavoro in sospeso: Chat con immagini, file, foto e anteprime; AI nelle build distribuite non deciso; Contatti; `directory.readonly` no; lingua e registro dei suggerimenti AI). |
