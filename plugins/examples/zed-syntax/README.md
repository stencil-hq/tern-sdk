# zed-syntax

Teaches Tern a language: `.zed` files, `zed` code blocks in Markdown and
diffs of `.zed` files are highlighted with the grammar in
`syntaxes/zed.sublime-syntax`. A plugin that ships grammars needs no Luau:
`plugin.toml` lists them under `syntaxes`, and Tern loads them beside the
built-in ones while the plugin is on.

```toml
syntaxes = ["syntaxes/zed.sublime-syntax"]
```

An entry may also name a folder, whose `*.sublime-syntax` files all load.
Edits apply as they are saved: open `sample.zed`, change the grammar, and
the file re-highlights. Turning the plugin off in Preferences › Plugins
takes its grammars away.

## Install

```sh
tern plugin install github.com/stencil-hq/tern-sdk/plugins/examples/zed-syntax
```

or, to load a clone in place and reload on every save:

```sh
git clone https://github.com/stencil-hq/tern-sdk
tern plugin link tern-sdk/plugins/examples/zed-syntax
```

Guide: <https://docs.stencil.so/tern/guides/syntaxes.html>.
