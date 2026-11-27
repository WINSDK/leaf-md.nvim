#!/bin/sh
# Builds the libghostty harness.
here=$(cd "$(dirname "$0")" && pwd)
dev=$(nix build --no-link --print-out-paths nixpkgs#libghostty-vt.dev)
lib=$(nix build --no-link --print-out-paths nixpkgs#libghostty-vt.out)
nix-shell -p gcc --run "gcc -O2 -Wall -o '$here/snap' '$here/snap.c' -I$dev/include -L$lib/lib -lghostty-vt -Wl,-rpath,$lib/lib -lutil"
