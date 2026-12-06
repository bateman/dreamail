Riferita a DreaMail 19d1ce9; i Contatti (C2) sono stati poi implementati con #278/#282, DEC-145.

# Gap analysis: Postie rispetto a DreaMail

Stato: sola analisi, 5 dicembre 2026. Nessun codice modificato, nessun build o script eseguito. Postie al commit `bb09ec2` (17 novembre 2026, versione 0.5.0 nel CHANGELOG); DreaMail su `origin/main` al commit `19d1ce9` (5 dicembre 2026). Riferimenti: `docs/registro-decisioni.md` §8.2 (componenti) e §8.3 (regole di integrazione). I percorsi Postie sono relativi alla radice del suo repository; quelli DreaMail a `Sources/DreaMail/` salvo dove indicato.

## Sintesi

1. **Codifica del `+` nelle query Gmail** (valore alto, costo basso): `GmailClient` non converte `+` in `%2B`; Google lo legge come spazio. Tocca la ricerca sul server (`from:a+b@…`), il controllo anti-duplicato `rfc822msgid:` e i `pageToken`. Postie lo fa e lo testa; DreaMail lo fa già in `CalendarClient`.
2. **Inviti superati nel thread** (medio-alto, basso-medio): in DreaMail un REQUEST vecchio resta rispondibile dopo un aggiornamento (SEQUENCE maggiore) o una cancellazione in un messaggio successivo. Postie lo blocca e lo testa.
3. **Contatti Google (People API)** (medio-alto, medio): assenti in DreaMail, già pianificati (`docs/plans/2026-12-05-parked-work-analysis.md` §3). Postie è un riferimento compatto per paginazione e cache.
4. **Copia locale delle bozze a ogni salvataggio** (medio, medio): Postie la scrive prima di Gmail; DreaMail solo offline o alla chiusura. Da fare nel DB cifrato, mai per le bozze PGP.
5. **Test di scenario del sync con transport finto** (medio, medio-alto): Postie copre end-to-end history scaduta, paginazione interrotta, rollback; DreaMail testa soprattutto funzioni pure.
6. **Rilettura dell'allegato quando l'`attachmentId` è rifiutato** (basso-medio, basso-medio).
7. **Guardie minori** (basso, basso): `pageToken` ripetuto, `historyId` non numerico o in calo, id interpolati nei path senza `pathSegment`, confronto del checkpoint al commit.
8. Il resto (OAuth, client Gmail, quota, outbox, parser ICS, sync, demo) è migliore o equivalente in DreaMail: **non portare**.
9. Licenza Postie MIT: compatibile; conservare l'avviso solo se si copia codice in misura sostanziale. Le proposte 1–7 sono adattamenti brevi, non copie.

## Licenza e dipendenze (regola 8.3.6)

- **Licenza del progetto**: `LICENSE` è MIT standard, copyright 2026 dell'autore di Postie. Obbligo: includere avviso di copyright e permesso in "copie o porzioni sostanziali". Se si porta codice riconoscibile (non solo l'idea), aggiungere l'avviso in un file sotto `Sources/DreaMail/Licenses/` e citare file e commit `bb09ec2` nella PR, come chiede 8.3.6.
- **Dipendenze** (`Postie.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `project.pbxproj:483-500`, entrambe `exactVersion`):
  - `GRDB.swift` 7.11.1 (revision `b83108d…`): DreaMail usa già GRDB, nella build DuckDuckGo con SQLCipher (`project.yml:20-27`). Nessun componente da portare deve introdurre un secondo GRDB o un secondo database (regola 8.3.3).
  - `Sparkle` 2.10.0 (revision `eef1a53…`): serve solo all'aggiornamento automatico; nessun candidato ne dipende.
  - Le licenze di GRDB e Sparkle **non sono verificate** in questo clone: i pacchetti non sono vendorizzati e non sono stati scaricati.
- **Da non riutilizzare**: `Configuration/Google.xcconfig:1-2` contiene il client ID OAuth di Postie; `Configuration/Info.plist` contiene feed e chiave pubblica Sparkle di Postie. DreaMail usa il client OAuth dell'utente (Milestone 1).
- **CI di Postie**: l'unico workflow è `.github/workflows/deploy-web.yml` (pubblica il sito). I test di Postie non girano in CI e non li abbiamo eseguiti: il loro stato è **non verificato**.

## Tabella dei rilievi

Verdetto: P = Postie migliore, = equivalente, D = DreaMail migliore. Costo: B basso (meno di mezza giornata), M medio (1–3 giorni), A alto (oltre).

| ID | Area | Postie | DreaMail | Verdetto | Valore | Costo |
|---|---|---|---|---|---|---|
| A1 | OAuth: flusso | `Postie/Gmail/GoogleOAuth.swift:38-112`, `WebSignIn.swift:19-36` | `Auth/OAuth.swift:6-9`, `154-189`, `250-393` | D | — | — |
| A2 | Token: conservazione e refresh | `AccountVault.swift:36`, `61`; `AccountStore.swift:156-182` | `Support/Keychain.swift:28`; `Gmail/AccessTokenCache.swift:6-45`; `Gmail/GmailClient.swift:333-383` | D | — | — |
| A3 | Identità dell'account | chiave `sub`: `GoogleOAuth.swift:4-9`, `180-187` | chiave e-mail: `GmailClient.swift:327`, `339` | P | basso | A |
| A4 | Rate limit, retry, quota | `GmailAPI.swift:32-35`, `70`, `86-161` | `GmailClient.swift:399-468`, `728-760`; `Gmail/GmailQuota.swift` | D | — | — |
| A5 | Retry di rete delle richieste idempotenti | `GmailAPI.swift:100-107`, `305-311` | `GmailClient.swift:419` (nessuno), `735-737`; `Support/ThreadOpReplay.swift` | = | basso | — |
| A6 | `+` nella query string | `GmailAPI.swift:540-541`; test `Tests/GmailAPITests.swift:34-49` | `GmailClient.swift:408-412`, `661-673`; corretto solo in `Calendar/CalendarClient.swift:962-967` | **P** | **alto** | B |
| A7 | Id nei path URL | `GmailAPI.swift:514-530` | `GmailClient.swift:531-542` usato in parte; interpolati a `695`, `704`, `718`, `1142`, `1147`, `1216`, `1222` | P | basso | B |
| A8 | `pageToken` ripetuto | `GmailSync.swift:200-202`; `GmailAPI.swift:392`, `439`, `467` | `Gmail/SyncEngine.swift:1605-1613`; `GmailClient.swift:1201-1212` | P | basso | B |
| A9 | Validazione `historyId` | `GmailSync.swift:43-52`, `195`; `GmailAPI.swift:249-252` | `SyncEngine.swift:1611` | P | basso | B |
| A10 | Risposte parziali (`fields`) | `GmailAPI.swift:223-225`, `264-281` | assente (nessun `"fields"` in `Gmail/`) | = | basso | — |
| A11 | Allegato con id rifiutato | `GmailAPI.swift:283-295` | `App/MailStore.swift:5795-5821`; `GmailClient.swift:1220-1228` | P | basso-medio | B-M |
| B1 | ICS: fusi orari e casi limite | `Calendar/ICalendarParser.swift:100-134` | `Support/CalendarInvite.swift:78-82`, `147-165`, `225-300`; `Support/ICSTimeZone.swift`; `Support/WindowsTimeZones.swift` | D | — | — |
| B2 | ICS: proprietà d'identità duplicate | `ICalendarParser.swift:45-48` | non verificato | ? | basso | B |
| B3 | Inviti superati nel thread | `Calendar/CalendarConversationModel.swift:119-140`; test `Tests/CalendarInvitationTests.swift:257`, `282` | assente: `CalendarInvite.swift:113-115`; `Store/CalendarRSVPStore.swift:78-87` | **P** | **medio-alto** | B-M |
| B4 | Risposta iTIP (REPLY) | `Calendar/ICalendarReply.swift:4-52` | `CalendarInvite.swift:761-850` | D | — | — |
| B5 | Stato da Google Calendar | `GmailAPI.swift:448-470`; `GoogleCalendarEvents.swift:53-71` | `Calendar/CalendarInvitePlan.swift:64-117`; `CalendarClient.swift:613-630`, `816-881` | D | — | — |
| B6 | Calendari dentro messaggi inoltrati | `Calendar/CalendarSource.swift:33`; test `CalendarInvitationTests.swift:158`, `244` | `Gmail/MessageParsing.swift:243-252` (escluso), ma `464-480` scende in tutte le parti | ? | basso | B |
| B7 | Test ICS | 27 `@Test` | 121 test in 5 file + corpus di 496 righe | D | — | — |
| C1 | Editor | WYSIWYG HTML: `Views/HTMLEditor.swift:194-240`, `328-357` | Markdown: `Support/ComposeFormatKeys.swift:1-12`; DEC-070 | scelta diversa | da decidere | A |
| C2 | Suggerimenti da Google Contacts | `GmailAPI.swift:412-445`; scope `GoogleOAuth.swift:45-47` | assente (ricerca sotto) | **P** | **medio-alto** | M |
| C3 | Copia locale della bozza | `Models/DraftSession.swift:94-124`; `Gmail/DraftRecoveryStore.swift:26-51` | `Support/DraftSavePolicy.swift:6-17`; `App/MailStore+Compose.swift:1061-1150` | **P** | **medio** | M |
| C4 | Coda di invio persistente | `Gmail/Outbox.swift:118-312` | `MailStore+Compose.swift:262`, `799-822`; `Support/ScheduledSendPolicy.swift:54`, `58`; `Support/OutboxUpload.swift` | = / D | — | — |
| C5 | Limite dimensione allegati | `Gmail/GmailSending.swift:192-213` | solo PGP: `PGP/PGPMessageSize.swift:20-22`; altri non verificato | P | basso | B |
| C6 | Quarantena allegati scaricati | `Gmail/AttachmentFiles.swift:83-100` | `MailStore.swift:5948-5957` | = | — | — |
| D1 | History 404 e ricostruzione | `Gmail/GmailSync.swift:122-181` | `SyncEngine.swift:157-170`, `544-625`, `1601-1647` | D | — | — |
| D2 | Checkpoint confrontato al commit | `Gmail/GmailCache.swift:337-342`, `395-397`; lease `24`, `153-180` | `SyncEngine.swift:1649-1654` | P | basso-medio | B |
| D3 | Offline e operazioni pendenti | rollback dell'azione: README, `Tests/OptimisticRemovalTests.swift` | `ThreadOpReplay.swift`, `OfflinePolicy.swift`, `ConnectivityMonitor.swift` | D | — | — |
| E1 | Test di scenario del sync | `Tests/GmailSyncTests.swift` (19 test), `GmailNetworkRecoveryTests.swift` | solo helper: `Tests/DreaMailTests/OlderMailTests.swift:196-241`, `ProgressiveFirstSyncTests.swift` | **P** | **medio** | M-A |
| E2 | Ampiezza dei test e CI | 332 `@Test`, nessuna CI | 5124 `func test` in 444 file, CI | D | — | — |
| E3 | Demo | `Models/SampleMail.swift`, `-PostieSelectionRegression` | `Support/DemoSeed.swift`, `DREAMAIL_DEMO`, demo Calendar e Chat | D | — | — |
| F1 | Dimensione testo lista separata dal corpo | CHANGELOG 0.5.0; `Models/ConversationListTextSize.swift` | una sola scala: `App/DreaMailApp.swift:85-100`, `292-301` | = (Gmail: zoom unico) | basso | — |
| F2 | Cartella "Archive" | `GmailAPI.swift:183-186` | "All Mail": `Support/MailboxFilters.swift:17`, `38` | = (Gmail: All Mail) | — | — |
| F3 | Aggiornamento automatico Sparkle | `Configuration/Info.plist` | `Support/UpdateChecker.swift`; DEC-009 | non applicabile | — | — |

## Dettagli per area

### 1. OAuth, token e Gmail API (P0)

**A1 – Flusso OAuth.** Postie usa un client di tipo iOS (nessun segreto), redirect su schema personalizzato e `ASWebAuthenticationSession`. Ha PKCE S256, `state` controllato e `prompt=select_account` (`GoogleOAuth.swift:73-112`). DreaMail usa un client "Desktop app" con redirect loopback su 127.0.0.1 (RFC 8252), PKCE S256 e `state`. Il listener ignora le richieste con `state` errato invece di chiudersi, ha limiti di connessione e un timeout di 5 minuti (`OAuth.swift:138`, `269-393`). Il segreto del client, non confidenziale per i client desktop, sta nel Keychain. Verdetto: DreaMail è più robusto. La 8.2 vieta di sostituire un client OAuth funzionante senza un beneficio dimostrato: non c'è.

**A2 – Token.** Postie salva refresh e access token in un JSON nel Keychain con `kSecAttrAccessibleAfterFirstUnlock` (`AccountVault.swift:61`). DreaMail tiene il refresh token con `…ThisDeviceOnly` (`Keychain.swift:28`, escluso da backup e migrazioni) e l'access token solo in memoria. Il refresh è unico per account e scarta il risultato se nel frattempo l'accesso è cambiato (`AccessTokenCache.swift:11-45`, `GmailClient.swift:333-383`). Su un 401, DreaMail invalida l'access token e riprova una volta (`GmailClient.swift:421-426`); Postie no, si affida alla scadenza. DreaMail è migliore.

**A3 – Identità.** Postie identifica l'account con il `sub` di Google, stabile se cambia l'e-mail (`GoogleOAuth.swift:4-9`). DreaMail usa l'indirizzo come chiave (client, Keychain `refreshToken.<email>`, righe del DB). Il caso (rinomina di un indirizzo Workspace) è raro e la migrazione toccherebbe DB, Keychain e UserDefaults. Valore basso, costo alto: annotare, non portare.

**A4 – Rate limit e quota.** Postie riprova 429 e 403 `rateLimitExceeded` dopo 2, 5, 12 e 30 s, rispetta `Retry-After` fino a 60 s, mette in pausa tutte le richieste e ne limita 4 in volo (`GmailAPI.swift:70`, `86-161`). DreaMail ha un secchio di quota a unità per endpoint, backoff con jitter, `Retry-After` dall'intestazione o dal corpo, penalità condivisa e tentativi per metodo (`GmailClient.swift:399-468`, `728-760`). DreaMail è migliore. Non verificato: se DreaMail limiti esplicitamente il numero di richieste concorrenti per account (esiste `Support/BoundedLanes.swift`, uso non controllato).

**A5 – Retry di rete.** Postie ripete una volta, dopo 1 s, le GET e le modifiche idempotenti (archive, trash, label). Non ripete mai invii e bozze, perché una risposta persa non prova che Gmail non abbia accettato (`GmailAPI.swift:100-107`; test `GmailNetworkRecoveryTests.swift:61`, `100`). DreaMail non ripete gli errori di rete in `requestData` (`GmailClient.swift:419`), ma ha un ciclo di 3 tentativi per i messaggi e accoda e riapplica le modifiche ai thread (`ThreadOpReplay.swift`). Equivalente nell'effetto; nulla da portare.

**A6 – `+` nella query string (da portare).** `URLComponents.queryItems` non codifica `+`; i server Google lo leggono come spazio. Postie lo sostituisce con `%2B` su ogni GET (`GmailAPI.swift:540-541`) e lo testa con `pageToken` e `q` (`GmailAPITests.swift:34-49`, `GmailHistoryAPITests.swift:30-40`). In DreaMail lo fa `CalendarClient.swift:962-967`, con un commento che enuncia la regola, ma non `GmailClient.requestData` (`GmailClient.swift:408-412`). Effetti possibili:
- ricerca sul server (`SyncEngine.searchServer`, `SyncEngine.swift:1148`, e `fetchAll` a `1312`) con un indirizzo `nome+tag@…`;
- controllo anti-duplicato prima di ripetere un invio (`MailStore+Compose.swift:811-822`): un Message-ID con `+` non verrebbe trovato, e l'invio verrebbe ripetuto;
- `pageToken` che contengano `+`.

Il comportamento di Google non è verificato in esecuzione in questa analisi; la regola è quella che DreaMail già applica a Calendar. Intervento: le stesse due righe di `CalendarClient` in `requestData`, più un test sull'URL costruito (`GmailListMessagesQueryTests.swift` oggi non copre `+`).

**A7 – Id nei path.** Postie rifiuta id con caratteri fuori da `[A-Za-z0-9-_.]` (`GmailAPI.swift:514-530`). DreaMail ha `pathSegment` (`GmailClient.swift:531-542`) e lo usa per label, filtri e `threads.get`. Messaggi, modifiche ai thread, bozze e allegati interpolano invece l'id grezzo (righe in tabella). Gli id vengono da Gmail o dal DB, quindi il rischio è basso; applicare `pathSegment` ovunque è difesa in profondità a costo minimo.

**A8, A9 – Paginazione e `historyId`.** Postie interrompe con errore se un `pageToken` si ripete (Calendar anche oltre 20 pagine). Accetta un `historyId` solo se è numerico e non inferiore al checkpoint (`GmailSync.swift:43-52`, `195-202`). In DreaMail `incrementalSync` cicla finché c'è un token, accumulando gli elementi in memoria, e adotta qualunque `historyId` ricevuto (`SyncEngine.swift:1605-1613`); `listDrafts` fa lo stesso (`GmailClient.swift:1201-1212`). Un server che ripete un token è un'ipotesi remota: valore basso, costo basso. Conviene se si tocca comunque quel codice.

**A10 – `fields`.** Postie riduce le risposte con `fields`, il che fa risparmiare banda ma non quota. DreaMail sceglie il formato per tipo di richiesta (`Support/HistoryFetchFormat.swift`) e usa le batch. Non portare.

**A11 – Allegato con id rifiutato.** Su 400 o 404 Postie rilegge il messaggio e ritrova l'allegato per `partId` (`GmailAPI.swift:283-295`); il commento dice che Gmail può riemettere gli id. DreaMail scarica con l'`attachmentId` salvato (`MailStore.swift:5818-5820`) e non salva il `partId` (`Store/Database.swift:220-231`). La premessa su Gmail **non è verificata**. Un ripiego economico: su 400 o 404, rileggere il messaggio con `refetchMessageFull` (`MailStore.swift:5723`) e riprovare con lo stesso nome file e la stessa dimensione.

### 2. Inviti ICS e RSVP (P1)

**B1 – Parser.** Postie è volutamente limitato. Un TZID che non è un identificatore IANA rende l'invito non supportato (`ICalendarParser.swift:105-107`); non legge VTIMEZONE né nomi Windows; rifiuta `RANGE` su RECURRENCE-ID (`69`); accetta solo durate semplici (`122-134`). DreaMail legge VTIMEZONE (`ICSTimeZone.swift`) e i nomi Windows (`WindowsTimeZones.swift`), e segnala l'orario non risolto invece di inventarlo (`CalendarInvite.swift:78-82`). Ha limiti di dimensione, lunghezza e SEQUENCE (`147-165`), pulisce il testo mostrato (`684-745`) e ricostruisce le righe di data per la risposta (`225-300`). DreaMail è migliore: niente da portare dal parser.

**B2 – Proprietà duplicate.** Postie rifiuta un VEVENT con più di un UID, DTSTART, DTEND, ORGANIZER, RECURRENCE-ID o SEQUENCE: è ambiguo e non deve produrre una risposta (`ICalendarParser.swift:45-48`). In DreaMail non ho verificato il comportamento: per RECURRENCE-ID tiene la prima (`CalendarInvite.swift:577`), per gli altri campi non è controllato. Proposta: un caso nel corpus (`Tests/DreaMailTests/Fixtures/ICSCorpus.swift`) che fissi il comportamento atteso.

**B3 – Inviti superati (da portare).** Postie considera superato un invito se, nello stesso thread, un messaggio successivo porta lo stesso UID dello stesso organizzatore con SEQUENCE maggiore, o uguale ma più recente. Lo è anche quando una cancellazione dell'intera serie colpisce un'occorrenza (`CalendarConversationModel.swift:119-132`). In quel caso i pulsanti si disattivano (`134-140`); lo coprono i test `CalendarInvitationTests.swift:257` e `282`. In DreaMail ogni scheda giudica solo il proprio invito (`isActionable`, `CalendarInvite.swift:113-115`). L'archivio delle risposte confronta SEQUENCE solo con la risposta salvata (`CalendarRSVPStore.swift:78-87`), e la ricerca di `supersed|newer|older|later` in `UI/CalendarInviteCard.swift` e `Calendar/` non trova nulla di simile. Effetto: dopo un "orario cambiato" o un "evento annullato", la vecchia scheda nel thread offre ancora Accetta e Rifiuta, e una risposta da lì porta la SEQUENCE vecchia. Intervento: un passaggio puro sul thread (inviti analizzati per messaggio → insieme dei superati), più test. Il comportamento di Gmail web in questo caso non è verificato qui.

**B4, B5 – Risposta e Calendar.** La REPLY di Postie scrive le date in UTC e non riporta VTIMEZONE (`ICalendarReply.swift:4-52`). Postie legge solo lo stato della risposta, in sola lettura (`GoogleCalendarEvents.swift:53-71`). DreaMail ricostruisce le righe di data e riporta la VTIMEZONE quando il TZID non è risolto (`CalendarInvite.swift:761-823`). Scrive la risposta sull'evento di Calendar con ETag, solo se UID, organizzatore, orario, titolo e luogo coincidono, altrimenti manda l'e-mail (`CalendarInvitePlan.swift:64-117`, `CalendarClient.swift:816-881`). DreaMail è migliore.

**B6 – Messaggi inoltrati.** Postie non cerca parti calendario dentro `message/rfc822` (`CalendarSource.swift:33`). DreaMail le esclude nella raccolta degli allegati (`MessageParsing.swift:243-252`). Però `inlineCalendarData`, usata per riscaricare un calendario inline, scende in tutte le parti (`464-480`) e potrebbe trovare per prima quella del messaggio allegato. Se il caso sia raggiungibile **non è verificato**: un test lo chiarisce a basso costo.

**B7 – Test.** I test ICS di DreaMail sono più ampi. Da Postie valgono come idee i casi B2, B3 e B6.

### 3. Composer, bozze e allegati (P1)

**C1 – Editor.** Postie modifica HTML in una WKWebView `contenteditable`, con il JavaScript della pagina disattivato e gli script dell'app in un mondo isolato, così che la posta citata non possa eseguire codice (`HTMLEditor.swift:194-240`, `328-357`). DreaMail ha un editor Markdown reso in HTML all'invio, e DEC-070 dice "l'editor resta Markdown". Gmail è WYSIWYG, ma una decisione registrata viene prima. Portarlo toccherebbe firme, citazioni, PGP e scorciatoie: costo alto. Decisione del proprietario, non un porting.

**C2 – Contatti Google.** Postie legge `people/me/connections` e `otherContacts` con paginazione protetta (`GmailAPI.swift:412-445`) e li tiene in cache con gli indirizzi visti nella posta (`Gmail/ContactBook.swift`). In DreaMail la ricerca di `people.googleapis`, `contacts.readonly` e `otherContacts` in `Sources/` non dà risultati: il completamento viene solo dalla posta sincronizzata (`Support/ContactMiner.swift`). È già analizzato in `docs/plans/2026-12-05-parked-work-analysis.md` §3 (due scope non ristretti, aggiornamento della schermata di consenso). Postie serve come riferimento; il codice va adattato a GRDB cifrato e a `GoogleHTTP`.

**C3 – Copia locale della bozza.** Postie scrive su disco una copia della bozza, allegati inclusi, a ogni salvataggio e prima di inviarla a Gmail. Ha una coda separata, così che una richiesta lenta non trattenga il lavoro nuovo, e scrive in modo atomico (`DraftSession.swift:94-124`, `DraftRecoveryStore.swift:26-51`). DreaMail tiene una copia locale solo se manca la rete o se la finestra si chiude dopo un rifiuto. Durante un salvataggio automatico rifiutato (401, 5xx), il testo resta solo nella scheda (`DraftSavePolicy.swift:6-17`), e un crash in quel momento lo perde. Se si porta:
- la copia va nel DB cifrato (tabella `LocalDraft`), non in file come fa Postie;
- le bozze cifrate o firmate restano escluse: non vanno mai in chiaro su disco (`MailStore+Compose.swift:1274-1282`, analisi 6.5).

**C4 – Coda di invio.** Postie ha una cartella Outbox con file per messaggio, backoff da 30 s a 1 h, abbandono dopo 24 h e ripresa al ritorno della rete (`Outbox.swift:118-312`). DreaMail mette in coda gli invii offline (`MailStore+Compose.swift:262`). Prima di ripetere un invio cerca il messaggio con `rfc822msgid:` (`799-822`); riprova ogni 60 s e dopo 15 min restituisce il messaggio al composer (`ScheduledSendPolicy.swift:54`, `58`). Le bozze offline vanno nella sua Outbox (`OutboxUpload.swift`). Equivalente o migliore in DreaMail; il controllo anti-duplicato dipende da A6.

**C5 – Limite allegati.** Postie blocca all'aggiunta oltre 18 MB di file, con un messaggio chiaro (`GmailSending.swift:192-213`). In DreaMail ho trovato un limite solo per i messaggi PGP (`PGPMessageSize.swift:20-22`, 35 MB). Per gli altri messaggi la ricerca di `25 MB`, `tooLarge`, `maxAttachment` e `attachmentLimit` non dà risultati: l'errore arriverebbe da Gmail all'invio (**non verificato** in esecuzione). Gmail web, oltre 25 MB, propone Drive. Valore basso.

### 4. Sync incrementale e recupero (P1)

**D1 – History scaduta.** Entrambi leggono il `historyId` prima dell'istantanea e poi riapplicano la history. Postie riconcilia i thread già in cache e scrive tutto in un'unica transazione (`GmailSync.swift:157-181`). DreaMail fa di più:
- riprende un primo sync interrotto;
- salva il checkpoint dopo ogni blocco, così un 429 costa un blocco solo;
- salva subito il nuovo id dopo la riconciliazione, per non ripartire all'infinito sotto quota (`SyncEngine.swift:544-625`, `1601-1647`).

DreaMail è migliore.

**D2 – Confronto al commit.** Postie scrive il nuovo checkpoint solo se quello nel DB è ancora quello atteso (`GmailCache.swift:341`, `395-397`). Un lease per account impedisce a una sessione revocata di scrivere (`24`, `153-180`). DreaMail aggiorna `historyId` senza confronto (`SyncEngine.swift:1649-1654`). Se due passaggi possano sovrapporsi, o se un sync possa scrivere dopo la rimozione dell'account, **non è verificato** (c'è `Support/AccountLifecycle.swift`, non esaminato a fondo). Un `WHERE historyId IS ?` costa poco, ma va valutato con le scritture a blocchi di D1.

**D3 – Offline.** Postie mostra la cache e annulla le azioni rifiutate. DreaMail lavora prima in locale, con operazioni in coda e riapplicate. DreaMail è migliore.

### 5. Test, fixture e demo (P1)

**E1 – Test di scenario.** Postie prova l'intero coordinatore di sync contro un transport finto, per esempio:
- history scaduta → ricostruzione (`GmailSyncTests.swift:117`, `138`);
- token ripetuti (`153`) e annullamento durante il reset dell'account (`164`);
- rollback su errore del DB (`236`);
- risposta persa di un invio, che non va ripetuto (`GmailNetworkRecoveryTests.swift:100`).

DreaMail ha l'infrastruttura (`GmailClient` accetta `testSession`; `OlderMailTests.swift:196-241` usa uno stub `URLProtocol`). Però nessun test porta `incrementalSync` o il ramo `historyExpired` → `fullBackfill` fino in fondo: in `Tests/` `historyExpired` compare solo in test di classificazione. Si porta il metodo, non il codice (Swift Testing contro XCTest, modelli diversi). Primo obiettivo: i quattro scenari sopra su `SyncEngine`.

**E2, E3.** DreaMail ha molti più test, una CI e una demo più ricca. Dalla modalità `-PostieSelectionRegression` (menu che simula un archivio esterno e un'archiviazione rifiutata) non serve nulla: DreaMail copre la selezione con test e UI test.

### 6. Funzionalità visibili presenti in Postie

Per ogni voce del README di Postie ho cercato il corrispettivo nel codice di DreaMail.

- **Assenti in DreaMail:** suggerimenti da Google Contacts (C2); editor WYSIWYG (C1, escluso da DEC-070).
- **Diverse:** dimensione del testo della lista separata dal corpo (F1): DreaMail ha una sola scala, come lo zoom di Gmail web. Cartella "Archive" (F2): DreaMail ha "All Mail", come Gmail.
- **Presenti in entrambi:** account multipli, outbox, annulla, selezione multipla, ricerca, allegati, inviti, badge del Dock, tema scuro.
- **Non verificato:** l'apertura di una bozza in una sola finestra (`DraftStorage.claim`, `DraftSession.swift:15-18`).

## Cosa non portare, e perché

- **OAuth di Postie** (A1–A3): DreaMail è più rigoroso (loopback con limiti, token solo in memoria, Keychain `ThisDeviceOnly`), e la 8.2 vieta di sostituirlo senza beneficio. Il client ID di Postie non va mai riutilizzato.
- **Client Gmail, quota e retry** (A4, A5, A10): quello di DreaMail tiene conto del costo per endpoint e delle batch; due client violerebbero la 8.3.3.
- **Parser ICS e REPLY** (B1, B4, B5): Postie rifiuta i casi che DreaMail risolve (VTIMEZONE, nomi Windows, RANGE).
- **Outbox a file** (C4): DreaMail ha già coda, controllo anti-duplicato e DB cifrato. I file JSON in chiaro di Postie andrebbero contro la cifratura locale.
- **Sync, cache e GRDB** (D1, D3): un secondo database e un secondo motore di sync sono esclusi dalla 8.3.3; quello di DreaMail è più robusto.
- **Editor WYSIWYG** (C1): contro DEC-070; casomai è una decisione di prodotto separata.
- **Sparkle e aggiornamenti** (F3): DEC-009 e l'updater proprio di DreaMail.
- **Scala del testo separata** (F1): Gmail usa uno zoom unico.

## Metodo e limiti

- **Commit analizzati:** Postie `bb09ec200f18095fa322256f5b7d3c2dd038cb76` (clone superficiale, 149 file, sorgenti in `Postie/` e test in `Tests/`); DreaMail `origin/main` a `19d1ce9`, letto con `git show` e `git grep`, senza checkout.
- **Lettura:** Postie è stato letto per intero nei file di rete, OAuth, sync, cache, outbox, bozze, allegati e calendario; viste e test solo nelle parti citate. DreaMail è stato letto nei file citati e cercato per parole chiave; ogni "assente" riporta la ricerca usata.
- **Non eseguito:** nessuna build, test, script o richiesta a Google. Tutti i comportamenti di Google citati (lettura del `+`, riemissione degli `attachmentId`, comportamento di Gmail web sugli inviti superati) sono **non verificati** in esecuzione.
- **Non verificato:**
  - le licenze di GRDB e Sparkle;
  - lo stato dei test di Postie;
  - in DreaMail: limite di concorrenza per account, gestione delle proprietà ICS duplicate, raggiungibilità del caso B6, protezione da scritture dopo la rimozione di un account, limite degli allegati non PGP, apertura di una bozza in una sola finestra.
- **Stime di costo:** indicative, da rivedere al momento della pianificazione. Ogni porting segue la 8.3: adattamento, test prima del merge, provenienza (file e commit) nella PR.
