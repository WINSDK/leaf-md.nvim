# leaf-md.nvim

A Neovim plugin that shows a Markdown file the same way
[leaf](https://github.com/DeepanshuMishraa/leaf) shows it. `:Leaf` turns the
current window into the reader. The goal is the same characters, in the same
cells, with the same colors as leaf, not "nice Markdown".

## Rules

- Do not run leaf (or anything else) in a Neovim `:terminal` to get the
  output. The plugin draws the page itself, in a normal buffer.
- Assume a modern terminal: Ghostty, with truecolor and the Kitty graphics
  protocol. Do not add fallbacks for Sixel, half blocks or 256 colors.
- Do not depend on image.nvim. If its code is useful, copy only the minimum
  that is needed into this plugin.
- A change is correct only when the libghostty test shows the same screen as
  leaf.

## Reference source

leaf is MIT licensed. This port tracks leaf **v0.21.3**, commit
`6efc88b64f3f11b8b2dcd779762b2c713cd3f02b`.

Clone it into `upstream/` (git ignores it):

```sh
jj git clone https://github.com/DeepanshuMishraa/leaf upstream
```

The Markdown path in leaf:

| File | Job |
|---|---|
| `src/markdown.rs` | Load the file: front matter, `\(..\)` math, images, Mermaid |
| `src/render.rs` | Lay out Markdown into rows of styled cells for a column width. This file decides the look. |
| `src/font.rs` | The two-row block letters of a short H1 |
| `src/syntax.rs` | Code block colors (lexers compiled from WebAssembly) |
| `src/viewer.rs` | Column position, footer, keys, scrolling, selection, links, figures (shared by all formats) |
| `src/follow.rs` | Where a clicked link leads |
| `src/math.rs`, `src/mermaid.rs`, `src/scale.rs`, `src/kitty.rs` | Equation and diagram pixels, scaling, Kitty uploads and placements |

When leaf changes, diff these files between the tracked commit and the new
one, port the change, then update the commit above.

## Architecture

- `lua/leaf/`: the port of leaf's layout and viewer logic, in Lua. Keep the
  structure and names of `render.rs` so that a diff against upstream maps to
  a diff here.
- `core/`: a Rust library that Lua loads with LuaJIT FFI. It holds what must
  give the same bytes as leaf: pulldown-cmark (the parser), htmd (HTML to
  Markdown), the Highlights lexers (`syntax.rs`), unicode-width, and the pixel
  pipeline copied from leaf (`figures.rs`, `mermaid.rs`, `scale.rs`: image
  decoding, ratex math, Pele diagrams, resvg, crops and Kitty encoding). Use
  the same crate versions as leaf's `Cargo.lock`. Do not put leaf's layout
  logic here.
- `test/`: the libghostty harness (the `snap` crate) and the cases.

`Cargo.toml` at the root is a workspace of both crates. `cargo build` builds
only `core`; `cargo build -p snap` needs libghostty-vt from pkg-config.

## Build and install

```sh
nix build
nix develop -c cargo build --release
```

`Cargo.lock` started as a copy of leaf's, so every shared crate keeps
leaf's version. lazy.nvim:

```lua
{ dir = "~/Projects/leaf-md.nvim", build = "cargo build --release", cmd = "Leaf" }
```

## Testing

```sh
nix flake check   # Rust unit tests + Neovim FFI smoke test + snap build
nix run .#test    # every case, every size, every key case against upstream leaf
```

Or inside `nix develop` (direnv enters it for you), which puts leaf and
`target/release` on PATH. `cargo snap` always builds the runner in release mode:

```sh
cargo build --release && cargo snap
```

Flags (after `--` with `cargo snap` or `nix run .#test`): `--jobs N` cases
at a time (default: one per CPU), `--out DIR` for snapshots and diffs
(default `test/out/`), `--leaf BIN` for another leaf binary, `--root DIR`
for the checkout to test (default: the one `snap` was built from). A snapshot holds every cell, the cursor's visibility and cell, and every Kitty
image placement with a hash of its pixels.

The `snap` crate is a library and a binary. The library (`test/src/lib.rs`,
`snap::snap`) runs a program in a PTY, sends its output to libghostty-vt
(`nixpkgs#libghostty-vt`, through the libghostty-rs bindings pinned to the
commit that tracks the same vt release), and returns every cell with its
resolved colors. libghostty-vt answers the terminal queries as Ghostty does.
The binary (`test/src/main.rs`) runs `leaf <file>` and `nvim -c Leaf <file>`
at the same size for each case and compares the two screens.

The cases are tables in `test/src/main.rs`: every file in `cases/` at four
sizes, key cases (`keys()`), and color cases (`THEMES`). Keys use `\e`, `\r`
and `\xNN`; `\,` waits for the screen to settle, which mouse drags need
(Neovim reports one mouse position per batch). Write key cases with the
helpers (`press`, `drag`, `release`, `click`, `WHEEL_DOWN`, `steps`) rather
than raw SGR codes. Neovim runs with Normal cleared, so both sides use the
terminal's colors. `snap` serves `cases/images/` for remote images, on a
port the OS picks; cases write the address as `127.0.0.1:8765` and `snap`
runs them on a copy with the real port. Wheel events need no `\,` between
them; only drags do.

Behavior leaf doesn't have can't be compared with leaf, so `own()` cases run
Neovim alone and compare its screen with `test/expected/NAME-COLSxROWS.nvim`.
`--update` saves those screens instead of checking them; read their diff before
you keep it. The leaf comparison runs with `cursor = false`, as leaf has no
reading cursor, and with leaf's `max_width` of 76.

## Where leaf and the plugin differ on purpose

- The reader uses your Neovim Normal colors; leaf uses the terminal's.
- The column is 90 cells wide at most by default; leaf's is 76. The leaf
  comparison sets `max_width = 76`.
- Splitting a reader (`:split`, `:vsplit`) gives the new window its own reader.
- Hovering a link (not in leaf) shows it bold, underlined and cyan, puts its
  destination in the footer, and asks Ghostty for a hand pointer (OSC 22),
  with focus in the reader or not.
- Neovim has no option to hide the cursor, so the reader sends `CSI ?25l`
  while it has focus.
- A reading cursor (`cursor = true`, the default): a block in the margin
  that `j`/`k` move, with `<C-d>`/`<C-u>` as Neovim has them.
- The reader redraws while you type in the source, and scrolls the least
  that shows the rows an edit changed.
- Selecting is Neovim's: a drag starts Visual mode (leaf's drag marks and
  copies on release), the `Visual` color goes from one end to the other, the
  terminal cursor shows the end that moves, `y` copies with no message, and
  scroll keys stop at the end of the page. `y` copies the page text, as
  leaf's drag does.
- In Visual mode a top-level H1, or a block with a table, math, an image or a
  diagram, shows its Markdown while the selection covers it, so `y` copies
  Markdown that pastes elsewhere as it was written. The view keeps its top
  row; the page may then show past its end, which leaf never does.
- In Normal mode the hidden cursor stays at the start of the text, so a
  motion like `w` can't move it out of sight; `v` starts where the reading
  cursor shows. The reading cursor takes Neovim's cursor color.
- Keys are Neovim's where leaf's would conflict: `<C-f>`/`<C-b>`, `gg`, counts,
  Visual mode `y` to copy, `<C-o>` as well as `H` for link history.

## Known limits

- Outside Rex, leaf takes light or dark from the terminal's color scheme
  report (`CSI ?996n`). Neovim's TUI keeps that reply to itself, so the
  plugin can't read it and takes light or dark from the background. The two
  differ only when the report and the background disagree; the `THEMES`
  cases cover every other combination. Inside Rex, leaf uses the background too.
