# feat/bimi-sender-logos

## docs/piano-sviluppo.md: Stato

| — | `feat/bimi-sender-logos` | — | Unito (livello standard): loghi dei mittenti (BIMI) come avatar nella conversazione, come Gmail, solo con DMARC superato sotto una policy restrittiva e un record con `a=`; impostazione "Show sender logos" (DEC-207, #405). |

## docs/piano-sviluppo.md: Prove

- ☐ **C-321** Loghi BIMI (branch `feat/bimi-sender-logos`, DEC-207): aprire una conversazione di un mittente con BIMI e VMC (per esempio una newsletter di un grande marchio con `p=reject`): l'avatar è il logo del marchio, non l'iniziale; un contatto con foto mostra la foto.
- ☐ **C-322** Loghi BIMI: Settings → Appearance → "Show sender logos" spento, o "Load remote images" su "Ask each time" (l'interruttore è disattivato): la stessa conversazione mostra l'iniziale; un messaggio in Spam mostra sempre l'iniziale.
- ☐ **C-323** Loghi BIMI: un messaggio già in cache prima della v105 di un mittente con BIMI prende il logo dopo l'apertura (una lettura `format=metadata`); un mittente con `p=none` o senza record resta con l'iniziale.

## CHANGELOG.md: Unreleased

- **Sender logos, as in Gmail.** A brand that publishes BIMI shows its logo
  as the sender's avatar in a conversation, when its mail passes Gmail's
  DMARC check under a strict policy. Gmail fetches logos through Google;
  DreaMail asks the sender's DNS and logo server directly, so Settings →
  Appearance → "Show sender logos" can turn it off, and it stays off while
  remote images are on "Ask each time".

## docs/registro-decisioni.md: Decisioni

| DEC-207 | **Loghi dei mittenti (BIMI) come avatar, come Gmail** (estende DEC-161) | Come Gmail: il logo del marchio è l'avatar del mittente nella conversazione; la foto di un contatto (DEC-161) ha la precedenza. Condizioni: DMARC superato per il dominio dell'indirizzo From (stessa regola della foto dei contatti) e policy restrittiva letta dal commento di Google nel primo `Authentication-Results` (`dmarc=pass (p=REJECT sp=… dis=…)`): `p` uguale a `quarantine` o `reject`, `sp` (se c'è) non `none`, `pct` (se c'è) 100; senza il commento nessun logo (nessuna lettura del record `_dmarc`). Nuova colonna `message.senderBimiDomain` (v105): il dominio, `""` se non vale, nil per i messaggi precedenti, che lo ricevono con la stessa lettura `format=metadata` di DEC-161 quando sono mostrati e i loghi sono attivi. Record: TXT `default._bimi.<dominio>` con il resolver di sistema (dnssd, nessuna dipendenza), poi, solo se il dominio non ha record, il dominio padre (ultime due etichette, senza Public Suffix List); più record BIMI, `l=` vuoto, non https o una lista valgono come rifiuto. Certificato: Gmail richiede un VMC o CMC; DreaMail mostra il logo solo se il record ha un `a=` https, ma non lo scarica né ne valida la catena (le radici VMC non sono nel portachiavi di sistema): rischio residuo, un dominio con DMARC restrittivo può mostrare un logo non suo (un dominio somigliante); l'indirizzo resta visibile. Logo: solo https con le regole delle immagini remote (host pubblico dopo il DNS, redirect controllati, nessun cookie), al massimo 32 KB, solo SVG Tiny PS (`baseProfile="tiny-ps"`), rifiutato con DTD o entità, script, attributi `on…`, animazioni, `image`, `a`, `foreignObject`, link o `url()` esterni, `@import`; mai in una web view: AppKit lo disegna una volta in un PNG da 64 px. Cache nel database cifrato (`senderLogo`, v105), per dominio: un logo si cerca di nuovo dopo 7 giorni, un dominio senza logo dopo un giorno, un errore temporaneo (DNS, rete) non si salva e si riprova al lancio successivo; al massimo 1000 domini. Privacy: Gmail passa per i server Google, DreaMail non può: il resolver DNS e l'host del logo vengono a sapere l'IP e che la posta di quel dominio è stata mostrata. Per questo l'impostazione "Show sender logos" (Settings → Appearance, attiva come in Gmail) e nessun logo con le immagini remote su "Ask each time", in Spam e nella demo. Nulla nei log, in Ask AI, in MCP o nella ricerca. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.28** | Aggiunta DEC-207: loghi dei mittenti (BIMI) come avatar, come Gmail (estende DEC-161). |
