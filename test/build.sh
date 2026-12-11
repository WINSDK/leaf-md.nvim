#!/bin/sh
# Builds the libghostty harness.
set -eu
here=$(cd "$(dirname "$0")" && pwd)

if command -v pkg-config >/dev/null 2>&1 && pkg-config --exists libghostty-vt; then
  cc=${CC:-gcc}
  cflags=$(pkg-config --cflags libghostty-vt)
  libs=$(pkg-config --libs libghostty-vt zlib)
  exec "$cc" -O2 -Wall -o "$here/snap" "$here/snap.c" $cflags $libs -lutil
fi

dev=$(nix build --no-link --print-out-paths nixpkgs#libghostty-vt.dev)
lib=$(nix build --no-link --print-out-paths nixpkgs#libghostty-vt.out)
nix-shell -p gcc zlib --run "gcc -O2 -Wall -o '$here/snap' '$here/snap.c' -I$dev/include -L$lib/lib -lghostty-vt -lz -Wl,-rpath,$lib/lib -lutil"
