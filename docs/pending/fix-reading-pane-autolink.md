# fix/reading-pane-autolink

## docs/piano-sviluppo.md: Stato

| — | `fix/reading-pane-autolink` | — | Unito (reading pane; livello standard; review ponytail e audit di sicurezza): nel corpo HTML gli URL `http(s)://` e `www.` scritti come testo e gli indirizzi email diventano link, come in Gmail sul web (DEC-128). Riconoscimento unico, quello del corpo solo testo (`PlainTextLinks`, ora anche `www.` e virgolette tipografiche finali); lo script iniettato chiede all'app i link dei nodi di testo e crea gli `<a>` con chiamate DOM; il clic segue la strada dei link esistenti. Thread demo t14 e UI test `ReadingPaneAutolinkUITests`. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-143** Link nel testo dei messaggi HTML (branch `fix/reading-pane-autolink`, DEC-128), con un account reale, confrontando con Gmail sul web: (1) un'email HTML con un URL scritto come testo (per esempio un invito a fare da revisore, "Accept or decline this invitation: https://…") lo mostra blu e sottolineato, e il clic lo apre nel browser predefinito; (2) un indirizzo email scritto come testo ("Contact … if you need assistance") è un link e il clic apre il compose di DreaMail (se è il client di posta predefinito), come i `mailto:`; (3) il punto o la parentesi chiusa dopo l'URL restano fuori dal link, le parentesi dentro l'URL (una pagina Wikipedia con `_(…)`) restano dentro; (4) `www.example.com` scritto come testo è un link; (5) il testo dentro un link esistente, dentro `<code>` e negli attributi non cambia; (6) in modalità scura i nuovi link hanno lo stesso colore di quelli già presenti; (7) un'email molto lunga (newsletter, digest) si apre senza rallentamenti visibili. |

## CHANGELOG.md: Unreleased

- **Web and e-mail addresses written as plain text in an HTML message are
  links, as in Gmail.** "Accept or decline: https://…" or "Contact
  someone@example.com" in a publisher's template is now blue, underlined
  and clickable. Links open as every other link in a message does: web
  addresses in the browser, e-mail addresses in a new message. Bare
  `www.` addresses are linked too, in plain-text messages as well.

## docs/registro-decisioni.md: Decisioni

| DEC-128 | **Link automatici nel corpo HTML, come Gmail** | Nel reading pane, gli URL `http://`, `https://` e `www.` e gli indirizzi email scritti come testo in un corpo HTML diventano link, come in Gmail sul web. (1) **Un solo riconoscimento**: quello del corpo solo testo (`PlainTextLinks`), esteso a `www.` (aperto come `http://`, solo con un dominio di primo livello noto, come l'autolink del compose) e alle virgolette tipografiche finali; le parentesi bilanciate restano nell'URL, la punteggiatura finale ne resta fuori; ammessi solo `http`, `https` e `mailto`. (2) **Sul DOM, mai sull'HTML grezzo**: uno script dell'app, dopo il passaggio del contrasto, raccoglie i nodi di testo e li manda all'app tramite un message handler con risposta; l'app risponde con intervalli UTF-16 e URL, e lo script divide i nodi e crea gli `<a href>` con chiamate DOM. Il testo mostrato è sempre la destinazione. Il JavaScript dei messaggi resta spento, quindi l'email non può chiamare l'handler. (3) **Esclusi**: il testo già dentro `<a>`, `script`, `style`, `textarea`, `code`, `kbd`, `samp`, controlli dei form, `title`, `noscript`, `template`, SVG e MathML; gli attributi non vengono letti. Il testo in `pre` è linkato: assunzione dal comportamento di Gmail sui messaggi preformattati, non confermata da una fonte di Google; `code` resta com'è scritto. (4) **Stessa strada dei link esistenti**: `decidePolicyFor`, lista degli schemi ammessi, apertura nel sistema; un `mailto:` apre il compose come prima. Nessuna richiesta di rete, nessuna anteprima. (5) **Limiti**: per documento al più 200.000 unità UTF-16 di testo esaminato, 2.000 nodi e 1.000 link; espressioni regolari senza quantificatori annidati sui caratteri dell'URL. |

## docs/registro-decisioni.md: Versioni

| 2026-12-04 | **0.70** | Aggiunta DEC-128: link automatici per URL e indirizzi email scritti come testo nel corpo HTML, con il riconoscimento del corpo solo testo (ora anche `www.`). |
