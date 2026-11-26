-- Character helpers that behave as Rust's `str` and `char` methods do.
local core = require("leaf.core")

local M = {}

--- The characters of a UTF-8 string, one string each.
function M.chars(s)
  local out = {}
  for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    out[#out + 1] = ch
  end
  return out
end

function M.codepoint(ch)
  local b1 = ch:byte(1)
  if b1 < 0x80 then
    return b1
  elseif b1 < 0xE0 then
    return (b1 - 0xC0) * 0x40 + (ch:byte(2) - 0x80)
  elseif b1 < 0xF0 then
    return ((b1 - 0xE0) * 0x40 + (ch:byte(2) - 0x80)) * 0x40 + (ch:byte(3) - 0x80)
  end
  return (((b1 - 0xF0) * 0x40 + (ch:byte(2) - 0x80)) * 0x40 + (ch:byte(3) - 0x80)) * 0x40 + (ch:byte(4) - 0x80)
end

function M.char(cp)
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
  end
  return string.char(
    0xF0 + math.floor(cp / 0x40000),
    0x80 + math.floor(cp / 0x1000) % 0x40,
    0x80 + math.floor(cp / 0x40) % 0x40,
    0x80 + cp % 0x40
  )
end

function M.is_whitespace(ch)
  if #ch == 1 then
    local b = ch:byte()
    return b == 32 or (b >= 9 and b <= 13)
  end
  return core.is_whitespace(M.codepoint(ch))
end

--- `str::trim`: without leading and trailing Unicode whitespace.
function M.trim(s)
  local chars = M.chars(s)
  local i, j = 1, #chars
  while i <= j and M.is_whitespace(chars[i]) do
    i = i + 1
  end
  while j >= i and M.is_whitespace(chars[j]) do
    j = j - 1
  end
  return table.concat(chars, "", i, j)
end

function M.trim_start(s)
  local chars = M.chars(s)
  local i = 1
  while i <= #chars and M.is_whitespace(chars[i]) do
    i = i + 1
  end
  return table.concat(chars, "", i)
end

--- `str::lines`: split at `\n`, dropping a `\r` before it and a final empty line.
function M.lines(s)
  local out = {}
  local start = 1
  while start <= #s do
    local nl = s:find("\n", start, true)
    local line = s:sub(start, (nl or #s + 1) - 1)
    if line:sub(-1) == "\r" and nl then
      line = line:sub(1, -2)
    end
    out[#out + 1] = line
    if not nl then
      break
    end
    start = nl + 1
  end
  return out
end

function M.starts_with(s, prefix)
  return s:sub(1, #prefix) == prefix
end

function M.ends_with(s, suffix)
  return suffix == "" or s:sub(-#suffix) == suffix
end

--- Every occurrence of `from` replaced by `to`, literally.
function M.replace(s, from, to)
  local out, start = {}, 1
  while true do
    local i, j = s:find(from, start, true)
    if not i then
      break
    end
    out[#out + 1] = s:sub(start, i - 1)
    out[#out + 1] = to
    start = j + 1
  end
  out[#out + 1] = s:sub(start)
  return table.concat(out)
end

return M
