# feature/chat-send

## docs/piano-sviluppo.md: Stato

| — | `feature/chat-send` | — | Unito (livello standard; review ponytail full e audit di sicurezza in parallelo): invio nel pannello Google Chat (PR A del piano `docs/plans/2026-12-05-chat-send-and-reactions.md`, DEC-141). Campo a pillola in fondo alla conversazione come Google Chat web: segnaposto "History is on" / "History is off" dalla cronologia dello spazio, pulsante emoji (palette caratteri di macOS), freccia di invio a destra, spenta col campo vuoto. Invio = manda, Maiusc+Invio = nuova riga. Il messaggio compare subito ("Sending…"); se l'invio fallisce resta, "Not sent", con Retry (stessi `messageId` e `requestId`: Google non lo pubblica due volte). Barra al passaggio del mouse: Rispondi (cita il messaggio nel campo; in uno spazio con nome la risposta va nel thread del messaggio) e ⋮ con solo "Copy text". Il consenso Chat chiede ora anche `chat.messages.create` e `chat.messages.reactions`; un account collegato prima continua a leggere e il pannello e le Impostazioni chiedono di ricollegarlo. Thread dei messaggi in cache (migrazione v89). Nessun testo dei messaggi nei log (DEC-121). Test unitari su richiesta, scope, errore 429 e Retry; test UI con il Chat attivo. Prove manuali: C-212, C-213. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-212** Invio in Google Chat (branch `feature/chat-send`, DEC-141): con un account personale ricollegato a Chat (il consenso elenca invio messaggi e reaction), in un DM il segnaposto dice "History is on" (o "History is off" dove la cronologia è disattivata); un messaggio scritto e mandato con Invio compare subito e in Google Chat web arriva una volta sola; Maiusc+Invio va a capo senza mandare; il pulsante emoji apre la palette e l'emoji scelta entra nel campo; in uno spazio con nome, Rispondi su un messaggio di un thread cita il messaggio, mostra "Replying in thread" e la risposta compare in quel thread in Google Chat web; in un DM Rispondi cita e manda un messaggio nuovo; "Copy text" nel menu ⋮ copia il testo senza i simboli di formattazione; senza rete il messaggio resta "Not sent" e Retry, tornata la rete, lo manda una volta sola.
- ☐ **C-213** Account Chat collegato prima dell'invio (branch `feature/chat-send`, DEC-141): con un account collegato col consenso precedente, le conversazioni si leggono come prima, il pannello dice "Reconnect Google Chat for … in Settings → Accounts to send messages.", la freccia di invio è spenta e Impostazioni → Account mostra "Needs new permissions" con "Reconnect…"; dopo il nuovo consenso l'avviso sparisce e l'invio funziona.

## CHANGELOG.md: Unreleased

- **Send messages in Google Chat.** The Chat panel's conversations now have
  Google Chat's compose field: "History is on" or "History is off", an emoji
  button and a send arrow. Return sends and Shift+Return starts a new line.
  A message shows at once; if it cannot be sent it stays, marked "Not sent",
  with Retry. Hover a message for Reply, which quotes it (in a named space
  the reply goes in its thread), and for Copy text. Chat now asks for
  permission to send messages and reactions: accounts connected before keep
  reading and are asked to reconnect.

## docs/registro-decisioni.md: Decisioni

| DEC-141 | **Google Chat: invio con `chat.messages.create` e `chat.messages.reactions`, non `chat.messages`** | Completa DEC-117 per l'invio (PR A del piano del 5 dicembre 2026). Il consenso Chat chiede, oltre agli scope di lettura, `chat.messages.create` (solo creare messaggi, sensibile) e già ora `chat.messages.reactions` (leggere, aggiungere e togliere reaction, sensibile) per la PR B, così il proprietario dà il consenso una volta sola: un'app installata non può estendere un consenso esistente. Non `chat.messages`, che permetterebbe anche di modificare ed eliminare qualsiasi messaggio dell'utente: minimo privilegio, come DEC-117. Lo scope concesso si legge dalla risposta del token (l'utente può togliere la spunta): un account collegato prima, o senza uno dei due scope, continua a leggere; le Impostazioni chiedono di ricollegarlo; il pannello lo chiede solo se manca `chat.messages.create`, e l'invio resta spento finché manca. Prima del primo rinnovo del token gli scope non sono noti (si salva solo il refresh token): la freccia resta spenta senza chiedere di ricollegare. Un invio senza lo scope non segna l'account come da ricollegare per la lettura. Richiesta: `POST spaces/{space}/messages` con `messageId` `client-…`, usato anche come `requestId` (riusati da Retry: per la documentazione di Google una richiesta con un `requestId` già usato restituisce il messaggio esistente invece di crearne un altro), risposta in un thread solo negli spazi con nome (`thread.name` e `messageReplyOption=REPLY_MESSAGE_FALLBACK_TO_NEW_THREAD`, che Google accetta solo lì); nei DM e nelle chat di gruppo Rispondi cita e manda un messaggio nuovo. Un 429 mette in pausa l'account con lo stesso backoff della lettura e il messaggio resta "Not sent". Il token va solo a `chat.googleapis.com`; nessun testo dei messaggi nei log (DEC-121). |

## docs/registro-decisioni.md: Versioni

| 2026-12-05 | **0.79** | Aggiunta DEC-141 (Google Chat: invio con `chat.messages.create` e `chat.messages.reactions`). |
