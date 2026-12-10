# c3ls

C3 code formatter and LSP.

## build

requires `c3c` in your path.

```sh
c3c build -O2
```

binary is in `build/c3ls`.

## lsp flags

* `--stdlib-path <path>`: path to C3 standard library.
* `--compiler-path <path>`: path to `c3c` executable.
* `--log-level <error|warn|info|debug>`: minimum log severity (default: `error`).
* `--log-path <path>`: file path to write logs to.
* `-v, --version`: print version and exit.
* `-h, --help`: print help manual.

### formatter flags

`c3ls --format [flags] [paths]`, compatible with [c3fmt](https://github.com/lmichaudel/c3fmt).

* `-i, --in-place`: rewrite files instead of printing them.
* `--stdin`: read input from stdin.
* `--stdin-filepath <path>`: path of the stdin file, used to find `.c3fmt`.
* `--stdout`: print the result (default).
* `-c, --config <path>`: config file to use instead of the nearest `.c3fmt`.
* `--default`: use the default config, ignoring any config file.
* `--check`: exit with an error and show a diff for files that are not formatted.

<details>
<summary><code>.c3fmt</code> config file</summary>

The nearest `.c3fmt` in a file's folder or above configures both `--format` and editor formatting. Without one, editor formatting uses the editor's indentation and final newline settings. One `key: value` per line, `#` starts a comment; missing keys keep their default.

| key | values | default | |
|---|---|---|---|
| `use_tabs` | `true`, `false` | `true` | indent with tabs |
| `tab_size` | integer | `4` | columns of a tab |
| `indent_width` | integer | `4` | spaces per level when `use_tabs: false` |
| `max_line_length` | integer | `150` | wrap longer lines; `0` disables |
| `max_blank_line_between_statements` | integer | `2` | blank lines kept in a row |
| `brace_style` | `ALLMAN`, `K&R`, `C_K&R`, `LINUX` | `ALLMAN` | opening braces on their own line: `ALLMAN` all, `K&R` none (also sets `else_on_newline: false`), `C_K&R` and `LINUX` only a function's |
| `else_on_newline` | `true`, `false` | `true` | `else` on its own line |
| `newline_at_eof` | `true`, `false` | `false` | end the file with a newline |
| `spaces_before_trailing_comment` | integer | `1` | spaces before a `//` after code |
| `align_assignments` | `true`, `false` | `true` | align `=` of consecutive declarations |
| `align_comments` | `true`, `false` | `true` | align trailing comments of consecutive lines |
| `align_case_bodies` | `true`, `false` | `true` | align bodies of consecutive one-line `case`s |
| `align_string_concat` | `true`, `false` | `false` | align wrapped string literals under the first one, else indent one level |
| `initializer_wrap` | `fill`, `one_per_line` | `fill` | items per line of an initializer too long for one line; a trailing comma always puts one per line |

Code between `// c3fmt off` and `// c3fmt on` is left as written.

</details>

### bindgen flags

* `--bindgen <header.h|directory>`: generate C3 bindings from a C header file ir a directory.
* `-o, --output <path>`: output file path (.c3 or .c3i) for bindings.
* `-m, --module <name>`: module name for generated bindings.
* `--type-prefix <prefix>`: type prefix for generated types (e.g. `RL`).
* `--strip-prefix <prefix>`: function prefix to strip (default: `<module>_`).
* `-I, --include <dir>`: include directory for clang.
* `-D, --define <macro>`: macro definition for clang.

## features

* diagnostics
* hover
* goto definition
* completion & resolve
* signature help
* references
* rename & prepare rename
* document & workspace symbols
* semantic tokens
* inlay hints
* folding ranges
* formatting & range formatting
* C binding generator (`--bindgen` & Quick Fix on missing ex:`import sqlite3;`)

## license

mit

## credits

> Special thanks to **m0tholith**, **Zathy**, and **ecoral360** for laying the groundwork and architecture for the C3 language server, and to **lmichaudel** for [c3fmt](https://github.com/lmichaudel/c3fmt).
