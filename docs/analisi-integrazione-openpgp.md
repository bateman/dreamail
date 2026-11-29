# Analisi: integrazione di firma e cifratura OpenPGP nel client

Stato: analisi, 29 novembre 2026. Nessuna decisione presa: le proposte vanno
approvate dal proprietario (il perimetro C di DEC-045 non è ancora avviato).

Legenda usata in tutto il documento:

- **[V]** verificato nel codice o nei documenti dei due repository, con il
  file indicato;
- **[A]** assunto: comportamento di altri client ricordato e non riverificato
  oggi, o conseguenza dedotta e non provata;
- **[P]** proposta di questo documento.

Indirizzi di esempio: solo `example.com`.

## 1. Sintesi

1. **[V]** La libreria `bateman/dreamail-openpgp` sul suo `main` (`f7b3155`,
   PR #14 del 29/11) sa già generare chiavi, firmare, cifrare e firmare+cifrare.
   **Non è ancora rilasciata**: DreaMail è fissata a `v0.2.0` (`b87eb51`), che
   sa solo verificare, decifrare e importare. Primo passo obbligato: release
   `v0.3.0` della libreria e spostamento del pin col workflow "Integrate
   dreamail-openpgp".
2. **[V]** La politica in uscita è volutamente stretta: firma solo con
   sottochiavi Ed25519 o P-256 nativi protette con Argon2id; cifra solo verso
   certificati che dichiarano SEIPD v2 e AES-GCM, con sottochiavi X25519 o
   P-256. **[A]** Ne segue che oggi le chiavi tipiche di GnuPG 2.4 (EdDSA
   "legacy", Curve25519 legacy, RSA, preferenza OCB di LibrePGP) non possono
   né firmare né ricevere messaggi cifrati da DreaMail. È il limite principale
   e va detto chiaro all'utente, non nascosto dietro un errore generico.
3. **[P]** Come Gmail: tutto spento per default; si attiva per account in
   Settings; nella finestra di composizione due interruttori (firma, cifra)
   e un lucchetto accanto ai destinatari che dice prima dell'invio chi potrà
   leggere il messaggio cifrato. Mai invio in chiaro dopo un errore.
4. **[P]** In lettura si tiene il modello già costruito (`PGPIndicator`,
   `PGPDisplay`): indicatore accanto al mittente con dettagli al clic; si
   aggiunge solo un'icona nell'elenco, calcolata senza decifrare.
5. **[P]** Una release della libreria e undici PR piccole nel client, in ordine;
   la prima è solo il cambio di pin.

## 2. La libreria: che cosa c'è e che cosa manca

### 2.1 Storia recente [V]

| Commit / tag | Data | Contenuto |
|---|---|---|
| `v0.1.0` (`adad8a1`) | 25/11 | Verifica, decifratura, import |
| `v0.1.1` (`4c66295`) | 25/11 | Decifratura del pacchetto OCB (tipo 20) di GnuPG 2.4 |
| `v0.2.0` (`b87eb51`) | 25/11 | Solo rinomina in DreaMail (`dm_pgp_*`). **Pin attuale** |
| #11, #12 | 26–28/11 | Aggiornamento automatico di rPGP, release con attestazione di provenienza |
| #14 (`f7b3155`) | 29/11 | API in uscita (policy v1) e correzioni di due audit (Ponytail e sicurezza) |

Fonti: `git log` della libreria, `README.md`, `docs/OUTBOUND.md`,
`docs/audits/2026-11-29/REPORT.md`; nel client `project.yml` e
`docs/DEPENDENCIES.md`.

### 2.2 API pubblica (`rust/include/dreamail_rpgp.h`) [V]

In entrata (già usate da `RPGPEngine.swift`):
`dm_pgp_verify_detached`, `dm_pgp_verify_cleartext`, `dm_pgp_decrypt`,
`dm_pgp_inspect_keys`, `dm_pgp_import_public`, `dm_pgp_import_secret`,
`dm_pgp_free`.

In uscita (solo su `main`, non nel binario fissato):

| Funzione | Che cosa fa |
|---|---|
| `dm_pgp_capabilities()` | Politica, profili, limiti e **predefiniti consigliati per il client** (vedi 2.3) |
| `dm_pgp_generate_key(options, passphrase, now)` | Chiave v6: primaria Ed25519 di sola certificazione, sottochiave Ed25519 di firma, sottochiave X25519 di cifratura (profilo `modern`; `nist_curves` usa P-256). Restituisce pubblica, segreta (Argon2id 64 MiB, AES-256-GCM) e **certificato di revoca**. Scadenza 2 anni per default, massimo 10 |
| `dm_pgp_sign_detached(data, certs, secret, passphrase, options, now)` | Firma staccata SHA-256 dei byte dati, senza normalizzazione: per PGP/MIME il client passa l'entità MIME canonica |
| `dm_pgp_plan_encryption(certs, options, now)` | Dice, **senza cifrare**, se ogni destinatario scelto è usabile, con quale sottochiave e quale cifrario; errore se anche uno solo non lo è |
| `dm_pgp_encrypt(...)` | SEIPD v2, AES-256-GCM (AES-128 solo se è il massimo comune), nessuna compressione, sempre anche verso il mittente |
| `dm_pgp_sign_encrypt(...)` | Firma dentro la cifratura (non firma staccata accanto al cifrato) |

Errori in uscita: `invalid_options`, `policy_violation`, `key_expired`,
`key_revoked`, `no_signing_key`, `no_encryption_key`, `bad_passphrase`,
`passphrase_required`, `recipient_key_not_accepted`, `no_common_algorithm`,
`randomness_unavailable`, `too_large`, `malformed`, `no_secret_key`,
`internal`. Nessun ritentativo in chiaro.

### 2.3 Predefiniti che la libreria consiglia al client [V]

Da `capabilities().client_defaults` (`rust/src/engine/outbound.rs:101`):
firma e cifratura spente finché non configurate; "firma sempre" solo come
scelta esplicita; firma accesa quando si chiede la cifratura; cifratura anche
verso sé stessi; PGP/MIME; chiave pubblica né allegata né pubblicata; cache
della passphrase in memoria per 5 minuti.

`docs/OUTBOUND.md` mette a carico del client: Keychain, MIME, rete, fiducia
indirizzo→chiave, **copie cifrate separate per i Ccn**, archiviazione delle
bozze, e il divieto di inviare in chiaro un messaggio protetto dopo un errore.

### 2.4 Limiti e problemi noti

| Limite | Fonte | Effetto sul client |
|---|---|---|
| Firma solo con sottochiavi Ed25519/P-256 **native**, mai con la primaria, mai RSA o EdDSA legacy | [V] `OUTBOUND.md` | [A] Le chiavi importate da GnuPG non firmano |
| Firma solo con chiavi protette Argon2id (64 MiB, 3 passate, 1–4 corsie, AES-256-GCM); altrimenti `policy_violation` prima di provare la passphrase | [V] `OUTBOUND.md` | [A] Una chiave GnuPG (S2K iterato + CFB) non firma nemmeno se l'algoritmo andasse bene. Serve una funzione di "ri-protezione" che la libreria non ha |
| Cifratura solo verso certificati con funzione SEIPD v2 e preferenza AES-GCM | [V] `outbound.rs:720` | [A] La maggior parte delle chiavi v4 in circolazione dà `no_common_algorithm`: cifrare funziona tra utenti DreaMail e con client RFC 9580 (OpenPGP.js 6, Sequoia recenti), da qualificare versione per versione |
| Nessuna fusione di certificati (aggiornamenti, rinnovi) | [V] `OUTBOUND.md`, DEC-064 | Una chiave rinnovata va eliminata e reimportata; il piano di cifratura rifiuta duplicati |
| Nessuna rete: niente WKD, keys.openpgp.org, Autocrypt | [V] `OUTBOUND.md` | Le chiavi dei destinatari arrivano solo per import manuale (perimetro D) |
| Nessuna intestazione protetta (oggetto cifrato) | [V] assente nell'API | L'oggetto viaggia in chiaro: va detto in composizione |
| Nessun cambio passphrase, nessuna esportazione della chiave segreta | [V] assente nell'API | Il backup va fatto alla generazione (la libreria restituisce i byte una volta sola) |
| Web of trust e revocatori designati non valutati | [V] `README.md` | Fiducia solo per conferma manuale dell'impronta (DEC-064) |
| Un vecchio messaggio firmato da una chiave poi scaduta risulta `key_not_valid` | [V] `README.md` | In lettura "chiave scaduta" anche per firme fatte quando era valida |
| rPGP 0.21.1 rifiuta circa 1 chiave Ed25519 su 256 (seme che inizia con `0x00`); `RPGPLinkedTests` instabile nell'1,2 % delle corse | [V] `docs/passaggio-orchestratore.md:202` | [A] Non verificato se colpisca anche `dm_pgp_generate_key`: se sì, una generazione su 256 fallisce (o produce una chiave che poi non si rilegge). La correzione va nella libreria (permesso di scrittura) e la segnalazione a rPGP richiede il sì del proprietario |
| Sotto-flusso in `aead_setup_rfc9580` su un ottetto AEAD sconosciuto | [V] DEC-068, `README.md` | Già mappato su `not_integrity_protected`; nessun lavoro nel client |
| Pacchetti di firma direttamente dentro il cifrato limitati solo dai 48 MiB (≈1,5 GB e 4 s al limite) | [V] `REPORT.md` | Decifrare fuori dal main thread (già così) e con un limite di tempo nell'interfaccia |
| Avvisi accettati RUSTSEC-2023-0071, RUSTSEC-2026-0387 (canali laterali di tempo) | [V] DEC-051 | Invariati |
| Chiamate sincrone e lente (Argon2id 64 MiB) | [V] `OUTBOUND.md` | Mai sul main thread né sul pool cooperativo; la cancellazione di un `Task` non interrompe la chiamata |
| L'audit del 29/11 è "parziale": la verifica finale indipendente non è completata | [V] `REPORT.md` | Da chiudere prima di dare la cifratura per finita |

## 3. Come DreaMail usa la libreria oggi [V]

- **Pin**: `project.yml:33` → `b87eb51` (`v0.2.0`); tabella e procedura in
  `docs/DEPENDENCIES.md` ("OpenPGP library").
- **Interruttore di build** `DREAMAIL_PGP` (`PGP/PGPFeatures.swift`): spento
  nella build distribuita; spento, nulla di OpenPGP gira e Settings non ha il
  pannello. La libreria è collegata comunque (DEC-060).
- **Seam** `OpenPGPEngine` (`PGP/OpenPGPEngine.swift`): solo perimetro B
  (verifica, decifra, import, elenco, eliminazione). Il commento dice già che
  il perimetro C aggiunge firma, cifratura e generazione.
- **Chiavi** (`PGP/PGPKeyStore.swift`): tabella `pgpKey` (v62) per account,
  certificato nel database cifrato, metà segreta nel Portachiavi di login
  (servizio `<bundle>.openpgp`, voce `secretKey:<IMPRONTA>:<account>`, non
  sincronizzabile), passphrase solo in memoria per account, cancellate a
  uscita, blocco schermo, sospensione, eliminazione di chiave o account
  (DEC-019).
- **Settings → OpenPGP keys** (`UI/PGPKeySettings.swift`): scelta account,
  "Import public key…", "Import your secret key…", foglio di conferma con
  impronta, indirizzi non verificati e avviso se un indirizzo è già di
  un'altra chiave (DEC-064), eliminazione.
- **Lettura** (`PGP/PGPInspection.swift`, `PGPSecurity.swift`,
  `PGPDisplay.swift`, `UI/PGPMessageViews.swift`, `ThreadDetailView.swift:2549`):
  indicatore accanto al mittente (`PGPIndicatorButton`) con popover di
  dettagli; testo decifrato o firmato mostrato solo come testo semplice;
  immagini remote bloccate per tutto il messaggio; parti cifrate dentro un
  messaggio più grande decifrate solo a richiesta (EFAIL); tutti i fallimenti
  di decifratura con lo stesso testo ("This message could not be decrypted.");
  marchio di firma solo se l'indirizzo firmato è quello mostrato come
  mittente (`PGPDisplay.bound`).
- **Fuori dalla vista**: il testo decifrato non va in indice di ricerca,
  contesto AI, notifiche o bozze sul server (`PGPRenderPolicy`).
- **Composizione**: nessun codice OpenPGP. `MailStore.send`
  (`App/MailStore+Compose.swift:542`) costruisce il messaggio con
  `MIMEBuilder.build` (`Gmail/MessageParsing.swift:1393`, `Bcc:` nel testo
  inviato) e lo passa a `messages.send` di Gmail. "Undo send" (10 s) e invio
  programmato tengono corpo e destinatari nella tabella `scheduledSend` del
  database cifrato. Le bozze si salvano su Gmail (`saveDraft`).
- **Elenco messaggi**: nessuna icona OpenPGP.

## 4. Attivazione per account

### 4.1 Interruttori [P]

- L'interruttore di build resta finché il perimetro C non è provato sul Mac
  del proprietario; poi diventa una preferenza per account, non globale.
- Settings → "OpenPGP" (rinomina del pannello "OpenPGP keys"), per account
  come oggi: sezione **"End-to-end encryption"** con
  - "Your key": nessuna / impronta, validità, scadenza, "Generate…",
    "Import…", "Back up…" (solo alla generazione, vedi sotto), "Revoke…";
  - "Sign messages by default" (spento);
  - "Encrypt messages by default when possible" (spento);
  - "Public keys of others" (l'elenco attuale).
- Gmail non ha OpenPGP; con S/MIME l'attivazione è dell'amministratore e la
  cifratura parte da sola quando tutti i destinatari hanno un certificato
  [A]. Qui manca un amministratore, quindi l'attivazione è dell'utente,
  per account; il comportamento "automatico se possibile" diventa la
  preferenza "Encrypt … when possible", spenta come consiglia la libreria.

### 4.2 Chiavi per account e per identità [P]

- Una chiave personale per indirizzo di invio ("Send mail as"), non solo per
  account: la libreria firma per `sender_fingerprint`, e il marchio in lettura
  dall'altra parte vale solo se lo user ID contiene l'indirizzo del `From`.
  Default: una chiave per l'indirizzo principale; gli alias la usano solo se
  la chiave ha uno user ID per loro, altrimenti la firma è spenta per quel
  `From` con la spiegazione.
- Schema: colonna `isDefaultForAddress TEXT NULL` su `pgpKey` (migrazione
  nuova), oppure tabella `pgpIdentity(accountId, address, fingerprint)`.
  Preferibile la tabella: un indirizzo, una chiave, senza ambiguità.

### 4.3 Generazione [P]

- Profilo `modern`; `nist_curves` solo in un menu "Advanced".
- User ID `Nome <indirizzo>` dall'identità di invio; scadenza 2 anni
  (default della libreria), con promemoria 30 giorni prima.
- Passphrase obbligatoria (la libreria rifiuta quella vuota), con conferma;
  `Data`, mai `String` dove si può evitare.
- Prima di poter usare la chiave: **salvataggio del backup** (chiave segreta
  protetta e certificato di revoca, in un file scelto dall'utente con
  `NSSavePanel`) e scrittura nel Portachiavi; solo dopo, la riga in `pgpKey`
  (stesso ordine di `addSecretKeysLocked`). Senza backup la generazione si
  può annullare ma non completare: la libreria non esporta la segreta più
  tardi.
- Ritentare una volta, in modo trasparente, se la generazione fallisce con
  `internal`/`malformed` finché non è chiarito il difetto `0x00` [A].

### 4.4 Import di chiavi esistenti [P]

- L'import di oggi resta. In più, dopo l'import della segreta, `inspect_keys`
  dice se la chiave può firmare e cifrare in uscita (la libreria riporta
  `outbound usability`). Se no: testo esplicito, per esempio "This key can
  decrypt mail, but DreaMail can't sign or encrypt with it: it uses an older
  format. Generate a new key to send protected mail." Mai un errore muto al
  momento dell'invio.
- Lavoro di libreria proposto (non indispensabile): funzione che ri-protegge
  una chiave importata con Argon2id; non risolve gli algoritmi legacy.

### 4.5 Portachiavi e passphrase [V]+[P]

- [V] Il Portachiavi va già bene per le chiavi generate: stessa voce, stesso
  servizio, stessa pulizia.
- [P] Cache della passphrase: oggi resta fino a blocco schermo o uscita;
  la libreria consiglia 5 minuti. Proposta: 5 minuti dall'ultimo uso per la
  **firma**, invariata per la lettura (cambiare la lettura è una decisione
  del proprietario, già presa in senso diverso).
- [P] Il certificato di revoca non va nel Portachiavi: solo nel file di
  backup dell'utente (chi ruba il Mac non deve poter revocare).

## 5. Firma, cifratura, entrambe

### 5.1 Scelte possibili [P]

| Stato | Quando | Formato |
|---|---|---|
| Niente | default | come oggi |
| Solo firma | interruttore "Sign" | PGP/MIME `multipart/signed` (RFC 3156) |
| Firma e cifratura | interruttore "Encrypt" (accende anche "Sign", come consiglia la libreria) | `multipart/encrypted` con `dm_pgp_sign_encrypt` |
| Solo cifratura | "Sign" spento a mano dopo "Encrypt" | `multipart/encrypted` con `dm_pgp_encrypt`; sconsigliato, offerto solo come scelta esplicita |

- Default per messaggio = preferenze dell'account (4.1).
- **Risposta** a un messaggio cifrato: "Encrypt" acceso e non spegnibile
  senza conferma ("The message you're replying to was encrypted. Send your
  reply unencrypted?"), come Thunderbird e Proton [A]. Risposta a un messaggio
  firmato: "Sign" acceso se l'account ha una chiave.
- **Inoltro** di un messaggio cifrato: stesso vincolo; il testo citato è il
  testo decifrato, quindi va solo nel corpo cifrato, mai nell'alternativa
  HTML ricostruita da Gmail (`htmlAlternative` non deve leggere `bodyHTML`
  del messaggio originale, che contiene l'armatura).

### 5.2 Destinatari senza chiave [P]

- Prima dell'invio, a ogni modifica dei destinatari (con debounce),
  `dm_pgp_plan_encryption` per ognuno: chi è "pronto", chi no e perché
  (nessuna chiave, chiave scaduta/revocata, formato non supportato).
- Con "Encrypt" acceso e un destinatario non pronto, "Send" è disattivato e
  il messaggio dice chi manca, con due azioni: "Remove recipient" e
  "Import key…". Nessun "Send unencrypted" automatico; spegnere "Encrypt" è
  un gesto separato dell'utente. Gmail S/MIME, invece, scende silenziosamente
  a TLS quando manca un certificato [A]: qui si discosta di proposito,
  perché la libreria vieta l'invio in chiaro dopo un errore e l'utente ha
  chiesto la cifratura esplicitamente. Da registrare come decisione.
- **Ccn**: una copia cifrata separata per ogni destinatario Ccn (i Ccn non
  devono comparire tra i destinatari del pacchetto cifrato di A/Cc), come
  richiede `OUTBOUND.md`. Più chiamate `messages.send`, un solo `Message-ID`
  per copia diverso; l'invio programmato e "Undo send" le trattano come un
  gruppo. In una prima versione si può più semplicemente **rifiutare Ccn con
  "Encrypt"** e dirlo; poi la copia separata.
- Fiducia: un destinatario è "pronto" solo se la sua chiave è nell'archivio
  dell'account ed è stata confermata dall'utente all'import (DEC-064).
  Nessuna chiave presa da un allegato o da Autocrypt senza conferma.

### 5.3 Allegati [P]

- PGP/MIME cifra l'intero albero MIME, allegati compresi: nessun lavoro in
  più oltre al limite. Limite della libreria: 32 MiB in chiaro
  (`max_payload`); Gmail accetta 25 MB per messaggio [A], quindi il limite
  pratico resta quello di Gmail, ma l'armatura aggiunge ~35 %: con "Encrypt"
  il controllo della dimensione va fatto sul messaggio armato.
- Allegati grandi via link Drive: non si cifrano; con "Encrypt" acceso il
  link Drive non va offerto (o va detto che il file non è cifrato).
- In lettura, gli allegati dentro un messaggio cifrato oggi non sono elencati
  ([V] `piano-sviluppo.md`, C-55): serve una PR dedicata (salvataggio su
  richiesta, mai anteprima automatica, mai in cache su disco).

### 5.4 PGP/MIME o inline [P]

- Solo PGP/MIME in invio (default della libreria e di Thunderbird [A]).
  Inline (`BEGIN PGP MESSAGE` nel corpo) non si genera: non copre allegati,
  HTML e set di caratteri. In lettura resta supportato com'è.
- Corpo: per la firma, entità `multipart/alternative` (testo + HTML) firmata
  così come costruita, CRLF, 7bit o quoted-printable (RFC 3156 vieta 8bit
  nella parte firmata); il `MIMEBuilder` va diviso in "costruisci l'entità"
  e "costruisci le intestazioni esterne". Per la cifratura, l'entità interna
  completa; intestazioni esterne minime.
- Oggetto: in chiaro (nessuna intestazione protetta nella libreria). Testo
  sotto la riga dell'oggetto quando "Encrypt" è acceso: "The subject is not
  encrypted."

## 6. Finestra di composizione

### 6.1 Controlli e posizione [P]

- Due pulsanti a icona nella barra in basso, a sinistra di "Send", nello
  stile di `footerButton`: `checkmark.seal` "Sign" e `lock` "Encrypt",
  pieni quando accesi. Nuovi casi in `ComposeToolbarItem` (si nascondono come
  gli altri), visibili solo se l'account ha una chiave utilizzabile.
- **Lucchetto nella riga dei destinatari**, a destra di "To", come Gmail
  S/MIME [A]: grigio (non cifrato), verde (tutti pronti), rosso (cifratura
  chiesta, qualcuno non pronto). Clic: popover con l'elenco destinatario per
  destinatario (pronto / nessuna chiave / chiave scaduta / formato non
  supportato) e i pulsanti "Import key…". Ogni chip senza chiave mostra un
  piccolo segnale quando "Encrypt" è acceso, come Proton [A].
- Apple Mail mette i due pulsanti accanto a "From" [A]; Thunderbird in
  barra con menu a discesa [A]. Qui si sceglie la barra in basso perché è
  dove DreaMail mette già gli strumenti, come Gmail.

### 6.2 Tastiera [P]

- ⌥⌘S "Sign" e ⌥⌘E "Encrypt" (Thunderbird usa scorciatoie simili [A]);
  da controllare contro `KeyBindings.swift` prima di fissarle. Voci nel menu
  "Message" con le stesse scorciatoie, per VoiceOver ed etichette di
  accessibilità ("Sign: on").

### 6.3 Stato prima dell'invio [P]

- Una riga sopra la barra, solo quando un interruttore è acceso:
  "Signed with your key 1A2B…" / "Encrypted to 3 recipients and you" /
  "Can't encrypt: no key for bob@example.com".
- "Send" e ⌘↩ disattivati finché lo stato è rosso.
- Al primo invio firmato di una sessione, richiesta della passphrase in un
  foglio sopra la finestra di composizione; la firma avviene **prima** di
  far partire il timer di "Undo send".

### 6.4 Errori [P]

| Errore libreria | Testo | Azione |
|---|---|---|
| `bad_passphrase`, `passphrase_required` | "That passphrase didn't unlock your key." | Richiede di nuovo |
| `key_expired`, `key_revoked`, `no_signing_key` | "Your key can't sign: it has expired / was revoked." | "Open OpenPGP settings" |
| `recipient_key_not_accepted`, `no_common_algorithm`, `no_encryption_key` | "Can't encrypt to bob@example.com: no usable key." | Torna al popover del lucchetto |
| `too_large` | "Too large to encrypt (32 MB limit)." | — |
| `randomness_unavailable`, `internal`, `malformed` | "DreaMail couldn't protect this message. It was not sent." | Il messaggio resta nella finestra |

In nessun caso il messaggio parte senza la protezione chiesta.

### 6.5 Bozze [P]

- Con "Encrypt" acceso, la bozza **non va su Gmail in chiaro**. Opzioni:
  1. bozza solo locale (tabella cifrata del database, come `scheduledSend`)
     — è il perimetro C già scritto nel piano ("bozze cifrate solo locali");
  2. bozza su Gmail cifrata verso sé stessi (Thunderbird lo fa per default
     [A]); visibile in Gmail web come armatura illeggibile.
  Proposta: (1), con un'etichetta "Saved on this Mac only" accanto allo
  stato del salvataggio. È più semplice e coerente con "il testo decifrato
  non va in una bozza sul server". Effetto: la bozza non si vede su altri
  dispositivi; va detto.
- Accendere "Encrypt" su una bozza già salvata su Gmail: la bozza sul server
  viene cancellata (DEC-019) e si continua in locale.
- Con solo "Sign" la bozza resta su Gmail in chiaro come oggi: si firma
  all'invio.
- "Undo send" e invio programmato: il messaggio **già firmato/cifrato** si
  salva in `scheduledSend`? Oggi la riga tiene il corpo in chiaro e il MIME
  si costruisce all'invio. Proposta: per i messaggi protetti si salva il
  raw finale (cifrato) e non il corpo; così l'invio programmato non richiede
  la passphrase più tardi e non tiene testo in chiaro su disco. Serve una
  colonna `rawMessage BLOB NULL` (migrazione).

### 6.6 Risposta e inoltro di posta cifrata [P]

- Il testo citato viene dalla lettura decifrata (`PGPCenter.Reading`), non
  da `Message.bodyText` (che è armatura); per farlo serve un accesso
  esplicito, oggi vietato fuori dalla vista: da aggiungere alla lista dei
  punti di accesso controllati (il test che limita chi entra in `PGP/`).
- La citazione decifrata non va nell'indice di ricerca né nel contesto AI.
- Funzioni AI ("AI draft") disattivate quando "Encrypt" è acceso.

## 7. Stato in lettura e nell'elenco

### 7.1 Che cosa fanno gli altri [A]

| Client | Dove | Come |
|---|---|---|
| Gmail web (S/MIME) | "Mostra dettagli" sotto il mittente | Righe "signed-by:" e "security:" con lucchetto: grigio "Standard encryption (TLS)", verde "Enhanced encryption (S/MIME)"; rosso "did not encrypt"; nessun badge nell'elenco |
| Apple Mail (S/MIME) | Intestazione del messaggio | "Security: Signed, Encrypted" con sigillo e lucchetto; avviso giallo se il certificato non è attendibile |
| Thunderbird | Pulsante "OpenPGP" nell'intestazione | Lucchetto e sigillo, con punto verde/giallo/rosso o "?"; clic: finestra con stato di firma e di cifratura e "View signer key" |
| Proton | Accanto al mittente e nell'elenco | Lucchetto blu (E2E Proton), verde (PGP); segno di spunta se la chiave è fissata; triangolo se la firma non verifica |

### 7.2 Proposta per la vista del messaggio [V]+[P]

Si tiene ciò che c'è ([V] `PGPDisplay.summary`, `PGPMessageViews.color`):
indicatore accanto al mittente, una riga di testo, icona SF Symbol, dettagli
al clic con impronta a gruppi di quattro e avviso "User IDs are stated by the
key; nobody has verified them". Gmail è il riferimento: niente bande
colorate su tutto il messaggio, solo l'indicatore.

| Stato | Icona | Tono | Testo (esistente) |
|---|---|---|---|
| Firma valida | `checkmark.seal.fill` | positivo | "Body signed by a@example.com" |
| Cifrato | `lock.fill` | positivo | "Encrypted" |
| Cifrato e firmato | `lock.fill` | positivo | "Encrypted, body signed by a@example.com" |
| Firma non valida | `xmark.seal.fill` | errore | "Invalid signature" |
| Chiave sconosciuta | `questionmark.circle` | neutro | "Can't verify the signature: unknown key" |
| Chiave scaduta/revocata | `exclamationmark.triangle.fill` | avviso | "Signed with an expired or revoked key" |
| Firmato da altri | `exclamationmark.triangle.fill` | avviso | "Signed, but not by the sender" |
| Solo una parte firmata/cifrata | `exclamationmark.triangle.fill` | avviso | "Only part of this message is …" |
| Decifratura fallita | `lock.slash` | errore | "This message could not be decrypted" |

Proposte di modifica, piccole:

- Separare nei dettagli "Key expired" da "Key revoked" anche nella riga
  breve (oggi è unica): una revoca è più grave di una scadenza. [P]
- Per "Chiave sconosciuta": pulsante "Import key…" nel popover. [P]
- Per "Key expired": nota "The key may have been valid when the message was
  signed; DreaMail can't tell." (limite [V] della libreria). [P]
- Per i messaggi inviati da sé: stesso indicatore (la cifratura verso sé
  stessi lo permette).

### 7.3 Nell'elenco [P]

- Gmail non mostra nulla nell'elenco [A]. Proposta minima: un `lock.fill`
  piccolo e grigio accanto alla data per le conversazioni con almeno un
  messaggio PGP/MIME cifrato, deciso **solo dalla struttura** (tipo MIME
  `multipart/encrypted` o armatura nel corpo, cioè `PGPDisplay.isCandidate`),
  senza decifrare e senza verdetto di firma. Nessuna icona per la firma
  nell'elenco: un verdetto di firma richiede il raw e le chiavi, e un marchio
  "verde" nell'elenco senza controllo sarebbe falsificabile.
- L'anteprima (snippet) di un messaggio cifrato: Gmail mostra l'armatura;
  sostituirla con "Encrypted message" in corsivo grigio.

## 8. Rischi di sicurezza

| Rischio | Stato oggi | Che cosa serve |
|---|---|---|
| **EFAIL** (esfiltrazione diretta via HTML, gadget CBC/CFB) | [V] Gestito in lettura: integrità obbligatoria (MDC/AEAD), solo testo semplice, contenuti remoti bloccati, parti cifrate dentro messaggi misti solo a richiesta | In uscita: solo SEIPD v2 AEAD [V]. Nella risposta: non citare HTML decifrato |
| **Contenuti remoti nella posta decifrata** | [V] `blocksRemoteContent` per tutto il messaggio | Invariato; mostrare il decifrato solo come testo è la difesa principale. Se un giorno si mostra HTML decifrato, CSP senza rete e nessun "carica immagini" |
| **Modello di fiducia** | [V] Conferma manuale dell'impronta; nessun web of trust; marchio solo se il `From` coincide con uno user ID | In uscita: cifrare solo verso chiavi confermate; mai associare in automatico una chiave a un indirizzo (vale anche per Autocrypt e WKD, perimetro D) |
| **Downgrade a chiaro** | — | Vietato dalla libreria [V]; nel client: nessun "send unencrypted" come azione di recupero, test che lo prova |
| **Ccn rivelati** | — | Copia separata o divieto (5.2) |
| **Oggetto in chiaro** | — | Avviso in composizione (5.4) |
| **Bozze e code** | [V] Bozze su Gmail, coda in `scheduledSend` in chiaro nel DB cifrato | Bozze locali; raw cifrato in coda (6.5) |
| **Log** | [V] La libreria non logga; rPGP logga solo se si installa un logger `log` | Il client non deve mai installarne uno; nessun `print`/`os_log` di corpi, chiavi, passphrase; test che cerca `Logger`/`print` in `PGP/` |
| **Passphrase in memoria** | [V] Azzerata "best effort"; copie `String` non raggiungibili | Usare `SecureField` + conversione immediata in `Data`; cache di 5 minuti per la firma |
| **Perdita della chiave** | — | Backup obbligatorio alla generazione |
| **Firma di testo diverso da quello mostrato** | — | Firmare l'entità MIME esatta che si invia; nessuna modifica (firma, footer, tracciamento) dopo la firma |
| **Interoperabilità** | [V] Provata solo con OpenPGP.js 6.3.3 e GnuPG in entrata | Qualifica manuale con Thunderbird, Proton, GnuPG prima di dichiarare il supporto |
| **Canali laterali** | [V] Due avvisi accettati (DEC-051) | Invariati |

## 9. Piano in PR piccole

Livelli secondo `CLAUDE.md`. Tutte dietro l'interruttore `DREAMAIL_PGP`,
che si toglie solo dopo (vedi sotto).

| # | PR (branch) | Contenuto | Livello | Test |
|---|---|---|---|---|
| 0 | libreria: `release v0.3.0` | Release della libreria (workflow Release, dispatch dell'orchestratore, DEC-059). Prima: chiarire il difetto `0x00` sulla generazione e chiudere la verifica finale dell'audit | — (altro repository) | CI della libreria; prova di generazione ripetuta (≥ 2.000 chiavi) |
| 1 | `deps/dreamail-openpgp-v0.3.0` | Solo il pin, col workflow "Integrate dreamail-openpgp" | Standard (dipendenza) | CI completa; `RPGPLinkedTests` invariati |
| 2 | `feature/openpgp-engine-outbound` | `OpenPGPEngine`: `capabilities`, `generateKey`, `signDetached`, `planEncryption`, `encrypt`, `signEncrypt`; errori tipizzati; chiamate su un thread dedicato | Standard | Fake engine; `RPGPLinkedTests` con chiavi generate: firma→verifica, cifra→decifra, cifra verso sé stessi, errori mappati |
| 3 | `feature/openpgp-key-generation` | Settings: genera, backup obbligatorio, Portachiavi, identità per indirizzo (migrazione) | Standard (storage, chiavi) | Ordine Portachiavi→riga e rollback; backup annullato = nessuna chiave; eliminazione account (DEC-019); migrazione |
| 4 | `feature/openpgp-outbound-usability` | Avviso "questa chiave non può firmare/cifrare" all'import e nell'elenco | Basso rischio | Test di `inspect_keys` con chiave RSA e EdDSA legacy (generate a runtime con gpg o fixture pubbliche) |
| 5 | `feature/openpgp-mime-builder` | `MIMEBuilder` diviso: entità interna + involucro `multipart/signed` / `multipart/encrypted` (RFC 3156) | Standard | Byte esatti, CRLF, niente 8bit nella parte firmata; lettura dei propri messaggi con `PGPInspection` |
| 6 | `feature/openpgp-compose-sign` | Pulsante "Sign", passphrase, firma prima di "Undo send", raw firmato in coda (migrazione `rawMessage`) | Standard | Firma → verifica in `PGPInspection`; undo; invio programmato senza passphrase; errore = niente invio |
| 7 | `feature/openpgp-compose-encrypt` | Pulsante "Encrypt", lucchetto e popover, piano per destinatario, Ccn rifiutati, nessun downgrade | Standard | Destinatario senza chiave blocca "Send"; Ccn; nessun percorso invia in chiaro; testo all'avviso oggetto |
| 8 | `feature/openpgp-local-drafts` | Bozze solo locali con "Encrypt", cancellazione della bozza server | Standard (storage, cancellazione) | Nessuna chiamata `drafts.create/update` con "Encrypt"; bozza server cancellata; account rimosso = bozze sparite |
| 9 | `feature/openpgp-reply-forward` | Citazione dal testo decifrato, "Encrypt" ereditato, AI spenta | Standard | Citazione non va in FTS né AI; conferma per spegnere "Encrypt" |
| 10 | `ux/openpgp-list-and-details` | Lucchetto nell'elenco, snippet "Encrypted message", "Import key…" e note nel popover | Basso rischio | Icona dalla sola struttura; nessun verdetto di firma nell'elenco |
| 11 | `feature/openpgp-attachments-in-encrypted` | Elenco e salvataggio degli allegati dentro un messaggio cifrato | Standard | Nessuna scrittura su disco senza azione; nessuna anteprima automatica |

Poi, separatamente: preferenza per account al posto dell'interruttore di
build (dopo la prova manuale sul Mac del proprietario), qualifica di
interoperabilità con altri client, perimetro D (WKD, Autocrypt, intestazioni
protette, fusione dei certificati).

## 10. Decisioni da chiedere al proprietario

1. Avviare il perimetro C (DEC-045 lo lascia al futuro).
2. Bloccare l'invio quando un destinatario non ha chiave, invece di scendere
   in chiaro come Gmail S/MIME (5.2).
3. Bozze cifrate solo locali (6.5, opzione 1).
4. Ccn con "Encrypt": prima rifiutati, poi copie separate (5.2).
5. Cache della passphrase di 5 minuti per la firma (4.5).
6. Lavoro nella libreria: difetto `0x00`, ri-protezione Argon2id delle chiavi
   importate, fusione dei certificati; e la segnalazione pubblica a rPGP.
