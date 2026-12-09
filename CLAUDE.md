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
- `test/`: the libghostty harness and the cases.

## Build and install

```sh
nix build
nix develop -c cargo build --release --manifest-path core/Cargo.toml
```

`core/Cargo.lock` started as a copy of leaf's, so every shared crate keeps
leaf's version. lazy.nvim:

```lua
{ dir = "~/Projects/leaf-md.nvim", build = "cargo build --release --manifest-path core/Cargo.toml", cmd = "Leaf" }
```

## Testing

```sh
nix flake check        # Rust unit tests + Neovim FFI smoke test + snap build
nix run .#test         # every case, every size, every key case against upstream leaf
nix run .#compare -- FILE COLS ROWS [LEAF_KEYS NVIM_KEYS]
```

Or inside `nix develop`:

```sh
test/build.sh
test/run.sh
test/compare.sh FILE COLS ROWS [LEAF_KEYS NVIM_KEYS]
```

Snapshots and diffs go to `test/out/`. A snapshot holds every cell, the
cursor's visibility, and every Kitty image placement with a hash of its
pixels. Where libghostty-vt differs from Ghostty, `snap.c` acts as Ghostty
does: it answers OSC 10/11/12/4 color queries, and it inflates `o=z` image
uploads itself because libghostty-vt's inflate crashes on them.

Keys in a case use `\e`, `\r` and `\xNN`; `\,` waits for the screen to
settle, which mouse drags need (Neovim reports one mouse position per
batch). Mouse events are SGR: `\e[<0;X;YM` press, `\e[<32;X;YM` drag,
`\e[<0;X;Ym` release. Neovim runs with Normal cleared, so both sides use the
terminal's colors. `run.sh` serves `cases/images/` on port 8765 for remote
images and puts node on PATH for Mermaid.

`test/snap.c` runs a program in a PTY, sends its output to libghostty-vt
(`nixpkgs#libghostty-vt`), answers the terminal queries, and prints every
cell with its resolved colors. A case runs `leaf <file>` and
`nvim -c Leaf <file>` at the same size and compares the two screens.

## Where leaf and the plugin differ on purpose

- The reader uses your Neovim Normal colors; leaf uses the terminal's.
- Splitting a reader (`:split`, `:vsplit`) gives the new window its own reader.
- Hovering a link (not in leaf) shows it bold, underlined and cyan, puts its
  destination in the footer, and asks Ghostty for a hand pointer (OSC 22).
- Neovim has no option to hide the cursor, so the reader sends `CSI ?25l`
  while it has focus.
- Keys are Neovim's where leaf's would conflict: `<C-f>`/`<C-b>`, `gg`, counts,
  Visual mode `y` to copy, `<C-o>` as well as `H` for link history.

## Known limits

- Outside Rex, leaf takes light or dark from the terminal's color scheme
  report (`CSI ?996n`). Neovim's TUI keeps that reply to itself, so the
  plugin can't read it and takes light or dark from the background. The two
  differ only when the report and the background disagree; `run.sh` covers
  every other combination. Inside Rex, leaf uses the background too.
- On macOS inside Rex, leaf reads the Rex app's own theme settings. That path
  isn't ported; this machine has no Rex app to test it against.

## Plan

### Phase 1: text layout (done)

- Port `render.rs` and the parts of `viewer.rs` that place the page (column
  position, footer). Write the rows into a read-only buffer. Colors use
  extmarks.
- `:Leaf` opens the current window as the reader. Re-render when the window
  width changes and when the source file is written.
- Many cases: headings, lists, quotes, alerts, code, tables, footnotes,
  definition lists, links, HTML blocks, wide characters, narrow and wide
  windows, scrolling.

### Phase 2: math, Mermaid and images (done)

- leaf's own renderers (ratex, Pele, resvg) in `core/`, so the images are the
  same pixels as leaf.
- Drawn with Kitty direct placements, as leaf's `kitty.rs` draws them, not
  Unicode placeholders: placeholders would put characters in the cells.
- `setup({ images = false })` turns images off: math shows its TeX and
  pictures are left out, as when leaf can't draw them.

### Phase 3: reader keys (optional, one at a time)

Find, bookmarks, reload on change. Persistent highlights, `@` ask agent and
read aloud are separate projects. Add one only when it is needed.

Port each key to a Neovim-friendly bind instead of copying leaf's key. For
example, use `/` and `n` for find and normal Neovim motions for scrolling,
not leaf's own keys where they conflict with Neovim habits.

### Later stage: editing (only when the user asks for it)

The rendered buffer is read-only for now. Editing in the rendered view is a
possible later stage. Do not start it until the user asks for it.

## Out of scope

- Reader fonts. leaf paints text as Kitty graphics in another font. Neovim can
  only use the terminal font.
- Every format that is not Markdown.
