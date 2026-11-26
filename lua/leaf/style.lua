-- ratatui's Style: colors and modifiers to add or remove. Colors are
-- strings: "i8" for an indexed color, "#rrggbb" for RGB, or a name such as
-- "LightBlue".
local bit = require("bit")

local M = {}

M.BOLD = 1
M.DIM = 2
M.ITALIC = 4
M.UNDERLINED = 8
M.REVERSED = 64
M.CROSSED_OUT = 256

M.DEFAULT = { add = 0, sub = 0 }

function M.fg(s, color)
  return { fg = color, bg = s.bg, add = s.add, sub = s.sub }
end

function M.add(s, m)
  return { fg = s.fg, bg = s.bg, add = bit.bor(s.add, m), sub = bit.band(s.sub, bit.bnot(m)) }
end

function M.remove(s, m)
  return { fg = s.fg, bg = s.bg, add = bit.band(s.add, bit.bnot(m)), sub = bit.bor(s.sub, m) }
end

function M.patch(s, other)
  return {
    fg = other.fg or s.fg,
    bg = other.bg or s.bg,
    add = bit.bor(bit.band(s.add, bit.bnot(other.sub)), other.add),
    sub = bit.bor(bit.band(s.sub, bit.bnot(other.add)), other.sub),
  }
end

function M.has(s, m)
  return bit.band(s.add, m) == m
end

function M.eq(a, b)
  return a.fg == b.fg and a.bg == b.bg and a.add == b.add and a.sub == b.sub
end

function M.key(s)
  return (s.fg or "") .. "/" .. (s.bg or "") .. "/" .. s.add
end

return M
