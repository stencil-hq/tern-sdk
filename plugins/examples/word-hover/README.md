# Word Hover

A window-only plugin that fills Tern's hover card in native file editors.
Rest the pointer on a word (or press ⌥K at the caret) in a file no language
server covers, and the card shows how often the unsaved text uses the word
and on which lines.

```sh
tern plugin install github.com/stencil-hq/tern-sdk/plugins/examples/word-hover
```

The plugin subscribes to `editor_hover`. Each event carries the pane, the
file's path and URI, the word, and its position and range as language servers
count them (zero-based lines, UTF-16 characters). `ev:read()` gives the
editor's text with unsaved changes; `ev:reply(markdown)` fills the card. A
plugin that asks a server or a program first can reply later, from its
callback, as long as the pointer is still on the word and the text has not
changed; `ev:reply` returns false otherwise.

Files with a language id (`ev.language`) are left to the language server's
own card. Full API: <https://docs.stencil.so/tern/reference/events.html#editor_hover>.
