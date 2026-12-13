#!/bin/sh
# Opens a file in Neovim with only this plugin, as `:Leaf` shows it.
exec nvim --clean --cmd "set rtp^=$(cd "$(dirname "$0")/.." && pwd)" \
  -c 'set cmdheight=0 laststatus=0 noruler noshowmode shortmess+=FIW' \
  -c 'hi Normal guifg=NONE guibg=NONE ctermfg=NONE ctermbg=NONE' \
  -c "runtime plugin/leaf.lua" -c Leaf "$@"
