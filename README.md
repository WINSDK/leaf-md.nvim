# leaf-md.nvim

[![Markdown typed on the left, :Leaf updating on the right](examples/demo.gif)](examples/demo.mp4)

A Neovim plugin that renders Markdown buffers the same way
[leaf](https://github.com/DeepanshuMishraa/leaf) shows them. Run `:Leaf` to turn the
current window into a reader with matching text layout, block-letter headings, syntax
highlighting, math formulas, Mermaid diagrams, and Kitty graphics images.

## Requirements

- **Neovim >= 0.12** (built with LuaJIT)
- A terminal with **truecolor** and the **Kitty graphics protocol** (such as Ghostty or
  Kitty) for images, equations, and diagrams
- **Rust toolchain** (`cargo`) when building from source
- Optional runtime tools on `PATH`:
  - `node` or `bun` for Mermaid diagrams
  - `curl` for remote images

## Installation

### Nix (Flakes)

Try it directly without installing:

```sh
nix run . -- examples/showcase.md
# then run :Leaf inside Neovim
```

Add it to your Neovim configuration from a flake input:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    leaf-md-nvim.url = "github:WINSDK/leaf-md.nvim";
  };
}
```

Use `inputs.leaf-md-nvim.packages.${pkgs.stdenv.hostPlatform.system}.default` in your
`programs.neovim.plugins`.

The Nix package compiles the Rust FFI library (`libleafcore`) and installs it alongside
the plugin automatically.

### lazy.nvim

```lua
{
  "WINSDK/leaf-md.nvim",
  build = "cargo build --release",
  cmd = "Leaf",
  opts = {},
}
```

### Manual / Other Plugin Managers

Clone the repository onto your Neovim `runtimepath` and build the Rust FFI library in
`core/`:

```sh
cargo build --release
```

## Usage

Open any Markdown file (for example [`examples/showcase.md`](examples/showcase.md)) and
run:

```vim
:Leaf
```

Run `:Leaf` again in the reader to go back to the Markdown buffer.

To edit and read side by side, `:Vleaf` opens the reader in a split to the right and
`:Hleaf` opens it in a split below. The cursor stays in the Markdown, and the reader
redraws as you type.

Opening splits from a reader window (`:split`, `:vsplit`) gives the new window its own
independent reader.

### Configuration

`require("leaf").setup(opts)` accepts:

```lua
require("leaf").setup({
  -- Maximum reading column width in cells.
  max_width = 90,
  -- Render math, Mermaid diagrams, and images using Kitty graphics.
  -- When false, math falls back to TeX and images are omitted.
  images = true,
  -- Milliseconds without a key in Insert mode before the reader redraws.
  typing_pause = 50,
  -- A reading cursor: a block in the margin on one row.
  -- j and k move it, and the page scrolls to keep it in view.
  cursor = true,
})
```

### Keymaps

Inside a `:Leaf` reader buffer:

| Key                              | Action                                     |
| -------------------------------- | ------------------------------------------ |
| `j`, `<Down>`, `<C-e>`, `<C-n>`  | Scroll down (supports counts)              |
| `k`, `<Up>`, `<C-y>`, `<C-p>`    | Scroll up (supports counts)                |
| `<C-d>` / `<C-u>`                | Scroll half a screen down / up             |
| `<C-f>`, `<Space>`, `<PageDown>` | Scroll a full screen down                  |
| `<C-b>`, `<PageUp>`              | Scroll a full screen up                    |
| `gg` / `G`                       | Jump to top / bottom                       |
| `<` / `>`                        | Narrow / widen reading column              |
| `=`                              | Toggle fit-to-window vs `max_width`        |
| `H`, `<C-o>` / `L`               | Link history back / forward                |
| `y` (Visual mode)                | Copy selected page text                    |
| `<Esc>`                          | Clear selection                            |
| `q`                              | Close reader and restore the source buffer |

Visual mode and mouse drags select text as in any Neovim buffer, and `y` copies it. While
the selection covers the title, a table, or a block with math, an image or a Mermaid
diagram, that block shows its Markdown, so `y` copies Markdown that pastes elsewhere
unchanged. The rows above stay where they are.

![A selection over a table and an image shows their Markdown; the math and the diagram below stay rendered](examples/selection.png)

A click follows a link. Hovering a link shows its destination in the footer and a hand
pointer, also while the cursor is in the Markdown beside the reader.

## Credits

All the design, layout and rendering in this plugin come from
[leaf](https://github.com/DeepanshuMishraa/leaf) by
[Deepanshu Mishra](https://github.com/DeepanshuMishraa). leaf-md.nvim only brings leaf's
Markdown reader into Neovim.

- The Lua code in `lua/leaf/` is a port of leaf's `render.rs`, `viewer.rs`, `font.rs`
  and `follow.rs`, and keeps their structure and names.
- The Rust code in `core/` uses leaf's pixel pipeline (images, math, Mermaid, scaling
  and Kitty encoding), its syntax colors, and its bundled Highlights lexers and Pele
  diagram renderer.

If you like how your Markdown looks here, use [leaf](https://leaf.dipxsy.app) itself
and consider [sponsoring its author](https://leaf.dipxsy.app/sponsor). leaf is MIT
licensed; see [`LICENSE`](LICENSE).
