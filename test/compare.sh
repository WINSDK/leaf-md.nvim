#!/bin/sh
# compare.sh FILE [COLS ROWS [LEAF_KEYS NVIM_KEYS]]
# Snapshots leaf and `:Leaf` on FILE through libghostty and diffs the screens.
# Exits 0 when they are the same. SNAP passes more options to snap, and
# REX_SESSION, when set, reaches both as it does in a Rex pane.
here=$(cd "$(dirname "$0")" && pwd)
file=$1 cols=${2:-80} rows=${3:-24}
out=${OUT:-$here/out}
mkdir -p "$out"
name=$(basename "$file" .md)${TAG:+-$TAG}-${cols}x$rows${4:+-$(printf "%s|%s" "$4" "${5:-}" | cksum | cut -c1-6)}
home=$(mktemp -d)
# A fresh home and environment, so neither reads settings, history or saved places.
run() {
  keys=$1
  shift
  env -i PATH="$PATH" ${REX_SESSION:+REX_SESSION=$REX_SESSION} ${LEAF_CORE_LIB:+LEAF_CORE_LIB=$LEAF_CORE_LIB} \
    HOME="$home" XDG_CONFIG_HOME="$home/c" XDG_DATA_HOME="$home/d" XDG_CACHE_HOME="$home/x" XDG_STATE_HOME="$home/s" \
    snap -c "$cols" -r "$rows" -s 700 $SNAP ${keys:+-k "$keys"} -- "$@"
}
run "${4:-}" "${LEAF:-leaf}" open "$file" > "$out/$name.leaf"
run "${5:-}" "$here/nvim.sh" "$file" > "$out/$name.nvim"
rm -rf "$home"
if diff -u "$out/$name.leaf" "$out/$name.nvim" > "$out/$name.diff"; then
  echo "same  $name"
else
  echo "DIFF  $name"
  exit 1
fi
