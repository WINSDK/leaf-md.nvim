#!/bin/sh
# Compares every case at several window sizes, then key presses: leaf's keys
# against the plugin's Neovim keys. Exits 1 when any screen differs.
here=$(cd "$(dirname "$0")" && pwd)
status=0
# Remote images come from a local server, and Mermaid needs a JavaScript
# runtime on PATH for both leaf and the plugin.
(cd "$here/cases/images" && exec python3 -m http.server 8765 --bind 127.0.0.1 >/dev/null 2>&1) &
server=$!
trap 'kill $server' EXIT
if ! command -v node >/dev/null 2>&1 && ! command -v bun >/dev/null 2>&1; then
  node=$(nix build --no-link --print-out-paths nixpkgs#nodejs 2>/dev/null | head -1)
  [ -n "$node" ] && PATH=$node/bin:$PATH
fi
sleep 1
for file in "$here"/cases/*.md; do
  for size in "80 24" "120 40" "40 30" "200 50"; do
    "$here/compare.sh" "$file" $size || status=1
  done
done
long=$here/cases/long.md
# file cols rows leaf-keys nvim-keys
while IFS='|' read -r file cols rows leaf nvim; do
  "$here/compare.sh" "$here/cases/$file" "$cols" "$rows" "$leaf" "$nvim" || status=1
done <<'KEYS'
long.md|80|24|jjjjj|jjjjj
long.md|80|24|jjjjj|5j
long.md|80|24|jjjjjkk|5jkk
long.md|80|24|\x04|\x04
long.md|80|24|\x04\x04\x15|\x04\x04\x15
long.md|80|24| | 
long.md|80|24| |\x06
long.md|80|24|  b|\x06\x06\x02
long.md|80|24|G|G
long.md|80|24|Gkkk|Gkkk
long.md|80|24|Gg|Ggg
long.md|40|30|G|G
long.md|120|40|\x04|\x04
code.md|80|24|G|G
tables.md|40|30|jjj|jjj
headings.md|80|24|<<<|<<<
headings.md|120|40|>>|>>
inline.md|200|50|=|=
inline.md|200|50|==|==
lists.md|40|30|>|>
basic.md|80|24|\e[<0;8;6M\,\e[<32;12;6M\,\e[<32;20;6M\,\e[<0;20;6m|\e[<0;8;6M\,\e[<32;12;6M\,\e[<32;20;6M\,\e[<0;20;6m
basic.md|80|24|\e[<0;5;6M\,\e[<32;30;8M\,\e[<32;6;9M\,\e[<0;6;9m|\e[<0;5;6M\,\e[<32;30;8M\,\e[<32;6;9M\,\e[<0;6;9m
basic.md|80|24|\e[<0;8;6M\,\e[<32;20;6M\,\e[<0;20;6m|:call cursor(6,8)\r\,v11ly
basic.md|80|24|\e[<0;3;6M\,\e[<32;4;8M\,\e[<0;4;8m|:call cursor(6,3)\r\,vjjy
basic.md|80|24|\e[<0;3;6M\,\e[<32;80;6M\,\e[<0;80;6m|:call cursor(6,3)\r\,Vy
inline.md|80|24|\e[<0;10;2M\,\e[<32;40;5M\,\e[<0;40;5m\,j|\e[<0;10;2M\,\e[<32;40;5M\,\e[<0;40;5m\,j
tables.md|80|24|\e[<0;4;3M\,\e[<32;20;6M\,\e[<0;20;6m|\e[<0;4;3M\,\e[<32;20;6M\,\e[<0;20;6m
links.md|80|24|\e[<0;9;6M\,\e[<0;9;6m|\e[<0;9;6M\,\e[<0;9;6m
links.md|80|24|\e[<0;45;6M\,\e[<0;45;6m|\e[<0;45;6M\,\e[<0;45;6m
links.md|80|24|\e[<0;62;6M\,\e[<0;62;6m|\e[<0;62;6M\,\e[<0;62;6m
links.md|80|24|\e[<0;3;7M\,\e[<0;3;7m|\e[<0;3;7M\,\e[<0;3;7m
links.md|80|24|\e[<0;39;7M\,\e[<0;39;7m|\e[<0;39;7M\,\e[<0;39;7m
links.md|80|24|\e[<0;9;6M\,\e[<0;9;6m\,H|\e[<0;9;6M\,\e[<0;9;6m\,H
links.md|80|24|\e[<0;9;6M\,\e[<0;9;6m\,H\,L|\e[<0;9;6M\,\e[<0;9;6m\,H\,L
images.md|80|24|jjj|jjj
images.md|80|24|jjjjjjjjjj|jjjjjjjjjj
images.md|80|24|\x04\x04|\x04\x04
images.md|80|24|G|G
images.md|80|24|Gkkkkk|Gkkkkk
images.md|40|30|G|G
math.md|40|30|jjjjj|jjjjj
math2.md|80|24|jjjjjjjj|jjjjjjjj
math2.md|80|24|G|G
diagrams.md|80|24|jjjjjjjjjjjj|jjjjjjjjjjjj
remote.md|80|24|jjjjjjjj|jjjjjjjj
images.md|80|24|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M
images.md|80|24|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M
images.md|80|24|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<64;40;10M\,\e[<64;40;10M|\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<65;40;10M\,\e[<64;40;10M\,\e[<64;40;10M
long.md|80|24|\e[<65;40;10M\,\e[<65;40;10M|\e[<65;40;10M\,\e[<65;40;10M
KEYS
# Colors: inside Rex (REX_SESSION set) leaf takes light or dark from the
# background; outside it, from the color scheme report. Dark and light
# backgrounds, with the report agreeing, disagreeing or missing.
while IFS='|' read -r tag background scheme rex; do
  for file in headings.md code.md quotes.md math.md; do
    TAG=$tag SNAP="-b $background -S $scheme" REX_SESSION=$rex \
      "$here/compare.sh" "$here/cases/$file" 80 24 || status=1
  done
done <<'THEMES'
dark-none|282c34|none|
light|f5f5f0|light|
light-none|f5f5f0|none|
rex-dark|282c34|dark|pane
rex-dark-light|282c34|light|pane
rex-light|f5f5f0|light|pane
rex-light-dark|f5f5f0|dark|pane
rex-none|f5f5f0|none|pane
THEMES
exit $status
