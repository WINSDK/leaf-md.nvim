#!/bin/sh
# Opens a file in Neovim with only this plugin, as `:Leaf` shows it.
root=${LEAF_PLUGIN_DIR:-$(cd "$(dirname "$0")/.." && pwd)}
exec nvim --clean --cmd "set rtp^=$root" \
  -c 'set cmdheight=0 laststatus=0 noruler noshowmode shortmess+=FIW' \
  -c 'hi Normal guifg=NONE guibg=NONE ctermfg=NONE ctermbg=NONE' \
  -c "runtime plugin/leaf.lua" -c Leaf "$@"
