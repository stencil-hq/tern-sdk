# Tern SDK has moved

The Tern SDK now lives in [`sdk/`](https://github.com/stencil-hq/tern/tree/main/sdk)
of [stencil-hq/tern](https://github.com/stencil-hq/tern), beside Tern's own source.
This repository is archived: file issues and pull requests at
[stencil-hq/tern](https://github.com/stencil-hq/tern/issues).

| Was | Now |
| --- | --- |
| `tern plugin install github.com/stencil-hq/tern-sdk/plugins/examples/jsonx` | `tern plugin install github.com/stencil-hq/tern/sdk/plugins/examples/jsonx` |
| `github.com/stencil-hq/tern-sdk/go/tern` | `github.com/stencil-hq/tern/sdk/go/tern` |
| `plugins/tern.d.luau` | `tern plugin types DIR`, or [`app/tern-plugins/types/tern.d.luau`](https://github.com/stencil-hq/tern/blob/main/app/tern-plugins/types/tern.d.luau) |

The Rust crate and the Python package keep their name, `tern-sdk`, on crates.io and
PyPI. The plugin docs are at [docs.stencil.so/tern](https://docs.stencil.so/tern/).

The files here are the last copy, kept so existing install commands and Go imports
still resolve; they get no further updates.
