#!/bin/sh
# Compares every case at several window sizes, then key presses: leaf's keys
# against the plugin's Neovim keys. Exits 1 when any screen differs.
here=$(cd "$(dirname "$0")" && pwd)
status=0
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
KEYS
exit $status
