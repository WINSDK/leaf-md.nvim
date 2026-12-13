# Development

Enter the Nix development shell (provides Rust, Neovim, `snap`, `leaf`, `nodejs`,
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

## Running the libghostty comparison suite

The comparison suite checks Neovim screen snapshots against upstream `leaf`:

```sh
# Run all cases or compare a single file directly via the flake
nix run .#test
nix run .#compare -- examples/showcase.md 80 24
```

Or run the scripts directly inside `nix develop`, which puts `snap` and `leaf` on PATH.
Neovim then loads `core/target/release`, so build it first. `LEAF=/path/to/leaf` tests
another leaf binary.

```sh
test/run.sh
test/compare.sh examples/showcase.md 80 24
```

Snapshots and diffs are written to `test/out/`. See [`CLAUDE.md`](CLAUDE.md) for details
on upstream tracking (`leaf` v0.21.3) and intentional differences.
