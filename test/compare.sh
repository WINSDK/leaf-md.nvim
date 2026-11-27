#!/bin/sh
# compare.sh FILE [COLS ROWS [LEAF_KEYS NVIM_KEYS]]
# Snapshots leaf and `:Leaf` on FILE through libghostty and diffs the screens.
# Exits 0 when they are the same.
here=$(cd "$(dirname "$0")" && pwd)
file=$1 cols=${2:-80} rows=${3:-24}
leaf=${LEAF:-$here/../.leaf-result/bin/leaf}
out=${OUT:-$here/out}
mkdir -p "$out"
name=$(basename "$file" .md)-${cols}x$rows${4:+-keys}
home=$(mktemp -d)
set -- "$file" "$cols" "$rows" "${4:-}" "${5:-}"
leaf_keys=; nvim_keys=
[ -n "$4" ] && leaf_keys="-k $4"
[ -n "$5" ] && nvim_keys="-k $5"
# A fresh home, so neither reads settings, history or saved places.
env -i PATH="$PATH" HOME="$home" XDG_CONFIG_HOME="$home/c" XDG_DATA_HOME="$home/d" \
  XDG_CACHE_HOME="$home/x" XDG_STATE_HOME="$home/s" \
  "$here/snap" -c "$cols" -r "$rows" -s 700 $leaf_keys -- "$leaf" open "$file" > "$out/$name.leaf"
env -i PATH="$PATH" HOME="$home" XDG_CONFIG_HOME="$home/c" XDG_DATA_HOME="$home/d" \
  XDG_CACHE_HOME="$home/x" XDG_STATE_HOME="$home/s" \
  "$here/snap" -c "$cols" -r "$rows" -s 700 $nvim_keys -- "$here/nvim.sh" "$file" > "$out/$name.nvim"
rm -rf "$home"
if diff -u "$out/$name.leaf" "$out/$name.nvim" > "$out/$name.diff"; then
  echo "same  $name"
else
  echo "DIFF  $name"
  exit 1
fi
