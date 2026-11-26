-- Port of leaf src/font.rs: the two-row "tiny" block font for large headings.
local core = require("leaf.core")
local util = require("leaf.util")

local GLYPHS = {
  ["0"] = { "▞█▚", "▚█▞" },
  ["1"] = { "▄█", " █" },
  ["2"] = { "▀█", "█▄" },
  ["3"] = { "▀▀█", "▄██" },
  ["4"] = { "█ █", "▀▀█" },
  ["5"] = { "█▀", "▄█" },
  ["6"] = { "█▄▄", "█▄█" },
  ["7"] = { "▀▀█", "  █" },
  ["8"] = { "███", "█▄█" },
  ["9"] = { "█▀█", "▀▀█" },
  ["A"] = { "▄▀█", "█▀█" },
  ["B"] = { "█▄▄", "█▄█" },
  ["C"] = { "█▀▀", "█▄▄" },
  ["D"] = { "█▀▄", "█▄▀" },
  ["E"] = { "█▀▀", "██▄" },
  ["F"] = { "█▀▀", "█▀ " },
  ["G"] = { "█▀▀", "█▄█" },
  ["H"] = { "█ █", "█▀█" },
  ["I"] = { "█", "█" },
  ["J"] = { "  █", "█▄█" },
  ["K"] = { "█▄▀", "█ █" },
  ["L"] = { "█  ", "█▄▄" },
  ["M"] = { "█▀▄▀█", "█ ▀ █" },
  ["N"] = { "█▄ █", "█ ▀█" },
  ["O"] = { "█▀█", "█▄█" },
  ["P"] = { "█▀█", "█▀▀" },
  ["Q"] = { "█▀█", "▀▀█" },
  ["R"] = { "█▀█", "█▀▄" },
  ["S"] = { "█▀▀", "▄▄█" },
  ["T"] = { "▀█▀", " █ " },
  ["U"] = { "█ █", "█▄█" },
  ["V"] = { "█ █", "▀▄▀" },
  ["W"] = { "█ █ █", "▀▄▀▄▀" },
  ["X"] = { "▀▄▀", "█ █" },
  ["Y"] = { "█▄█", " █ " },
  ["Z"] = { "▀█", "█▄" },
  ["!"] = { "█", "▄" },
  ["?"] = { "▀█", " ▄" },
  ["."] = { " ", "▄" },
  ["+"] = { "▄█▄", " ▀ " },
  ["-"] = { "▄▄", "  " },
  ["_"] = { "  ", "▄▄" },
  ["="] = { "▀▀", "▀▀" },
  ["@"] = { "▛█▜", "▙▟▃" },
  ["#"] = { "▟▄▙", "▜▀▛" },
  ["$"] = { "▖█▗", "▘█▝" },
  ["%"] = { "▀ ▄▀", "▄▀ ▄" },
  ["&"] = { "▄▄█", "█▄█" },
  ["("] = { "▄▀", "▀▄" },
  [")"] = { "▀▄", "▄▀" },
  ["/"] = { "  ▄▀", "▄▀  " },
  [":"] = { "▀", "▄" },
  [";"] = { "  ", "▄▀" },
  [","] = { " ", "█" },
  ['\''] = { "▀", " " },
  ["\""] = { "▛ ▜", "   " },
  [" "] = { " ", " " },
}

local M = {}

local function glyph(ch)
  local first = core.upper(util.codepoint(ch))
  return GLYPHS[util.char(first)]
end

--- Whether the font has a letter for every character of `text`.
function M.covers(text)
  for _, ch in ipairs(util.chars(text)) do
    local _, count = core.upper(util.codepoint(ch))
    if count ~= 1 or not glyph(ch) then
      return false
    end
  end
  return true
end

--- The two rows of `text` set in the font.
function M.render(text)
  local top, bottom = {}, {}
  local chars = util.chars(text)
  for i, ch in ipairs(chars) do
    local g = glyph(ch)
    if g then
      top[#top + 1] = g[1]
      bottom[#bottom + 1] = g[2]
      if i < #chars then
        top[#top + 1] = " "
        bottom[#bottom + 1] = " "
      end
    else
      top[#top + 1] = " "
      bottom[#bottom + 1] = " "
    end
  end
  return { table.concat(top), table.concat(bottom) }
end

--- Width in columns of `text` set in the font.
function M.width(text)
  return #util.chars(M.render(text)[1])
end

return M
