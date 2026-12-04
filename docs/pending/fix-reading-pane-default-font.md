# fix/reading-pane-default-font

## CHANGELOG.md: Unreleased

- **HTML mail without a declared font reads in Arial.** As in Gmail on the
  web, the reading pane now falls back to Arial, Helvetica, sans-serif instead
  of a serif font, tables included. Any font the message sets itself still wins; `<pre>`,
  `<code>` and `<tt>` stay monospace.
