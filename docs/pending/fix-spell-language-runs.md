# fix/spell-language-runs

## docs/piano-sviluppo.md: Stato

| — | `fix/spell-language-runs` | — | Unito (livello standard): controllo ortografico con lingue scelte (Impostazioni ▸ Spelling ▸ Check spelling in) su macOS 27.2 (`MultilingualSpellTextView.swift`). I paragrafi di un controllo vanno ad AppKit uno alla volta, il successivo quando arrivano i risultati del precedente: su 27.2 una richiesta successiva della stessa vista faceva perdere quella ancora in corso, e un paragrafo precedente poteva restare senza sottolineature. Con le lingue in automatico nulla cambia. Lo schema DreaMailTests lancia i test con `-NSAllowContinuousSpellChecking YES` (AppKit lo legge una volta per processo): un Mac con il default globale a NO faceva fallire i test del controllo ortografico. Test unitari. Prove manuali: C-236. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-236** Lingue scelte su macOS 27.2 (branch `fix/spell-language-runs`), con la casella demo: Impostazioni ▸ Spelling ▸ Check spelling in = due lingue (es. italiano e inglese); in una nuova bozza scrivere un paragrafo italiano con un errore (es. «grazie per il mesaggio») e sotto un paragrafo inglese con un errore (es. «thanks for the notse»): entrambi gli errori sono sottolineati, anche quello del primo paragrafo, e le parole corrette di ciascuna lingua no.

## CHANGELOG.md: Unreleased

- **Spelling with chosen languages on macOS 27.2.** With two or more
  languages in Settings ▸ Spelling ▸ Check spelling in, a typo in an
  earlier paragraph of a draft could stay unmarked: the paragraphs are now
  checked one after the other.
