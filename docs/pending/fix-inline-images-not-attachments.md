# fix/inline-images-not-attachments

## docs/piano-sviluppo.md: Stato

| — | `fix/inline-images-not-attachments` | — | Unito (livello basso rischio): le immagini `cid:` usate dal corpo non sono allegati, come in Gmail. |

## docs/piano-sviluppo.md: Prove

- ☐ **C-255** Un messaggio con firma a immagine (`cid:`) non mostra la striscia allegati, né "N allegati" in testata, né la graffetta in lista; un'immagine inline non usata dal corpo resta un allegato (branch `fix/inline-images-not-attachments`).

## CHANGELOG.md: Unreleased

- **Signature images are not attachments.** An image the message body shows
  through `cid:` (a logo in a signature) is no longer listed as an
  attachment, in the strip, the "N attachments" header or the list paperclip,
  as in Gmail. An inline image the body does not use is still listed. Messages
  already synced keep their old paperclip until they are fetched again.
