# fix/unsubscribe-dkim-one-click

## docs/piano-sviluppo.md: Stato

| — | `fix/unsubscribe-dkim-one-click` | — | Unito (livello standard): l'annullamento iscrizione con un clic (POST RFC 8058) parte solo se l'`Authentication-Results` di Google in cima riporta `dkim=pass` per una firma `DKIM-Signature` il cui `h=` copre `List-Unsubscribe` e `List-Unsubscribe-Post`; altrimenti mailto o link nel browser (DEC-199, issue #382). Migrazione v103: le righe già salvate perdono il clic singolo. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-298** Un clic con firma DKIM (branch `fix/unsubscribe-dkim-one-click`, DEC-199): una newsletter di un grande mittente (es. un servizio noto con "Unsubscribe" accanto al mittente) appena ricevuta; Unsubscribe conferma e annulla l'iscrizione senza aprire il browser né inviare un'e-mail.
- ☐ **C-299** Senza firma valida niente POST: un messaggio con `List-Unsubscribe` HTTPS e `List-Unsubscribe-Post` ma senza firma DKIM che li copra (es. inviato da un server di prova); Unsubscribe invia l'e-mail di disiscrizione se c'è un mailto, altrimenti apre il link nel browser.
- ☐ **C-300** Messaggi già scaricati: dopo l'aggiornamento, una newsletter ricevuta prima offre ancora Unsubscribe, ora via mailto o browser, mai con il POST.

## CHANGELOG.md: Unreleased

- **Safer one-click unsubscribe.** DreaMail sends the one-click unsubscribe
  request only when Gmail reports a valid DKIM signature covering the
  unsubscribe headers (RFC 8058); otherwise Unsubscribe sends the unsubscribe
  e-mail or opens the link in the browser. Messages already downloaded use
  that fallback.

## docs/registro-decisioni.md: Decisioni

| DEC-199 | **Un clic per annullare l'iscrizione solo con firma DKIM verificata da Google (RFC 8058 §4)** | Il POST con un clic parte solo se il primo `Authentication-Results` del messaggio (quello in cima, aggiunto alla consegna) ha authserv-id `mx.google.com` e una clausola `dkim=pass` il cui `header.b` e dominio (`header.i`, o `header.d`, uguale a `d=` o suo sottodominio) indicano una sola `DKIM-Signature` del messaggio (più firme con lo stesso prefisso: nessun clic singolo, una copia aggiunta in transito potrebbe imitarlo), con `h=` che elenca sia `List-Unsubscribe` sia `List-Unsubscribe-Post`; i due header devono comparire una volta sola (DKIM firma solo l'ultima copia). Header più in basso non contano: possono venire da qualsiasi hop precedente. Nessun allineamento con il dominio di From o dell'URI: RFC 8058 e i requisiti di Google per il clic singolo chiedono solo la firma che copre i due header. Altrimenti si usa il ripiego già esistente: mailto, poi il link HTTPS nel browser. La verifica avviene alla lettura del messaggio (`List-Unsubscribe-Post` si salva vuoto); la migrazione v103 svuota il valore delle righe salvate prima, che passano al ripiego. Issue #382. |

## docs/registro-decisioni.md: Versioni

| 2026-12-11 | **1.21** | Aggiunta DEC-199: un clic per annullare l'iscrizione solo con firma DKIM verificata da Google (RFC 8058 §4). |
