# Development

Enter the Nix development shell (provides Rust, Neovim, `libghostty-vt`, `leaf`, `nodejs`,
`curl`, `stylua`, and `nixfmt`):

```sh
nix develop
```

Build and run Rust unit tests:

```sh
cargo build --release
cargo test
```

Run Nix flake checks (builds `leafcore`, `leaf-md-nvim`, `snap`, and runs a headless
Neovim FFI smoke test):

```sh
nix flake check
```

## Running the libghostty comparison suite

The comparison suite checks Neovim screen snapshots against upstream `leaf`:

```sh
nix run .#test
```

Or run `cargo snap` (always a release build) inside `nix develop` or direnv, which puts `leaf` and
`target/release` on PATH:

```sh
cargo build --release && cargo snap
```

Cases run in parallel, `--jobs N` at a time (default: one per CPU). `--leaf BIN`
tests another leaf binary. Snapshots and diffs go to `test/out/`, or to `--out DIR`. See
[`CLAUDE.md`](CLAUDE.md) for details on upstream tracking (`leaf` v0.21.3) and
intentional differences.

What the reader does that leaf doesn't (the reading cursor, `<C-d>`/`<C-u>` with it,
redrawing while you type, scrolling to an edit) has its own cases, `own()` in
`test/src/main.rs`. These compare Neovim's screen with the one saved in `test/expected/`.
After an intended change to that behavior, save the new screens, then read the diff:

```sh
nix run .#test -- --update
```
