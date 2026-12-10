# leaf-md.nvim

A Neovim plugin that renders Markdown buffers the same way
[leaf](https://github.com/DeepanshuMishraa/leaf) shows them. Run `:Leaf` to turn the
current window into a reader with matching text layout, block-letter headings, syntax
highlighting, math formulas, Mermaid diagrams, and Kitty graphics images.

![Neovim running :Leaf on examples/showcase.md](examples/preview.png)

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
  build = "cargo build --release --manifest-path core/Cargo.toml",
  cmd = "Leaf",
  opts = {},
}
```

### Manual / Other Plugin Managers

Clone the repository onto your Neovim `runtimepath` and build the Rust FFI library in
`core/`:

```sh
cargo build --release --manifest-path core/Cargo.toml
```

## Usage

Open any Markdown file (for example [`examples/showcase.md`](examples/showcase.md)) and
run:

```vim
:Leaf
```

Opening splits from a reader window (`:split`, `:vsplit`) gives the new window its own
independent reader.

### Configuration

`require("leaf").setup(opts)` accepts:

```lua
require("leaf").setup({
  -- Maximum reading column width in cells (leaf's `reader.max_width`).
  max_width = 76,
  -- Render math, Mermaid diagrams, and images using Kitty graphics.
  -- When false, math falls back to TeX and images are omitted.
  images = true,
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

Mouse click follows links, dragging selects and copies text, and hovering a link previews
its destination in the footer.

## Development & Testing

Enter the Nix development shell (provides Rust, Neovim, `libghostty-vt`, `nodejs`,
`python3`, `curl`, `stylua`, and `nixfmt`):

```sh
nix develop
```

Build and run Rust unit tests:

```sh
cargo build --release --manifest-path core/Cargo.toml
cargo test --manifest-path core/Cargo.toml
```

Run Nix flake checks (builds `leafcore`, `leaf-md-nvim`, `snap`, and runs a headless
Neovim FFI smoke test):

```sh
nix flake check
```

### Running the libghostty comparison suite

The comparison suite checks Neovim screen snapshots against upstream `leaf`:

```sh
# Run all cases or compare a single file directly via the flake
nix run .#test
nix run .#compare -- examples/showcase.md 80 24
```

Or run the scripts directly inside `nix develop` (set `LEAF=/path/to/leaf` or build
`.leaf-result` if not using the flake runner):

```sh
test/build.sh
test/run.sh
test/compare.sh examples/showcase.md 80 24
```

Snapshots and diffs are written to `test/out/`. See [`CLAUDE.md`](CLAUDE.md) for details
on upstream tracking (`leaf` v0.21.3) and intentional differences.

## License

MIT — see [`LICENSE`](LICENSE). Portions derived from
[leaf](https://github.com/DeepanshuMishraa/leaf) (MIT).
