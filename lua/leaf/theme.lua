-- The terminal's colors, asked for the way leaf asks (src/theme.rs and
-- src/scheme.rs), so headings get the same mixed colors. The palette also
-- turns leaf's indexed colors into RGB for 'termguicolors'.
local M = {}

-- Filled from the terminal's replies.
M.background = nil
M.foreground = nil
M.cursor = nil
-- A cell's size in pixels, from `CSI 16 t`.
M.cell = nil
-- The terminal's color scheme report (`CSI ?996n`): true for light.
M.scheme_light = nil
M.ansi = {}

local NAMED = {
  Black = 0,
  Red = 1,
  Green = 2,
  Yellow = 3,
  Blue = 4,
  Magenta = 5,
  Cyan = 6,
  Gray = 7,
  DarkGray = 8,
  LightRed = 9,
  LightGreen = 10,
  LightYellow = 11,
  LightBlue = 12,
  LightMagenta = 13,
  LightCyan = 14,
  White = 15,
}

--- viewer.rs `parse_color_reply`.
local function parse_color(value)
  local rgb = value:match("rgba?:(.*)")
  if not rgb then
    return nil
  end
  local out = {}
  for hex in (rgb .. "/"):gmatch("([^/\7\27]*)[/\7\27]") do
    if #hex < 1 or #hex > 4 or not hex:match("^%x+$") then
      return nil
    end
    local max = 2 ^ (4 * #hex) - 1
    out[#out + 1] = math.floor(tonumber(hex, 16) * 255 / max)
    if #out == 3 then
      return out
    end
  end
  return nil
end

local function on_reply(seq)
  local h, w = seq:match("^\27%[6;(%d+);(%d+)t")
  if h then
    M.cell = { tonumber(w), tonumber(h) }
  end
  -- viewer.rs `parse_scheme_reply`.
  local scheme = seq:match("%?997;(%d)n")
  if scheme == "1" then
    M.scheme_light = false
  elseif scheme == "2" then
    M.scheme_light = true
  end
  for osc in seq:gmatch("\27%]([^\27\7]*)") do
    local code, value = osc:match("^(%d+);(.*)$")
    local color = value and parse_color(value)
    if color then
      if code == "10" then
        M.foreground = color
      elseif code == "11" then
        M.background = color
      elseif code == "12" then
        M.cursor = color
      elseif code == "4" then
        local index = tonumber(value:match("^(%d+);"))
        if index and index < 16 then
          M.ansi[index] = color
        end
      end
    end
  end
end

--- theme.rs `is_light`.
function M.is_light(c)
  return math.floor((c[1] * 299 + c[2] * 587 + c[3] * 114) / 1000) > 140
end

--- theme.rs `mix`.
local function mix(bottom, top, amount)
  local function channel(b, t)
    return math.floor(b + (t - b) * amount + 0.5)
  end
  return { channel(bottom[1], top[1]), channel(bottom[2], top[2]), channel(bottom[3], top[3]) }
end

function M.hex(c)
  return string.format("#%02x%02x%02x", c[1], c[2], c[3])
end

--- The theme leaf builds from the replies, or nil when they are not enough.
local function theme()
  local a = M.ansi
  if not (M.background and a[1] and a[2] and a[4]) then
    return nil
  end
  return { background = M.background, blue = a[4], magenta = a[5] or a[4], green = a[2] }
end

--- agent.rs `inside_rex`: a Rex pane sets REX_SESSION or REX_BLOCK.
local function inside_rex()
  for _, name in ipairs({ "REX_SESSION", "REX_BLOCK" }) do
    if vim.trim(vim.env[name] or "") ~= "" then
      return true
    end
  end
  return false
end

--- scheme.rs `Scheme::detect` off macOS: the theme leaf draws with, or nil,
--- and whether it is light.
function M.colors()
  local hint = vim.trim(vim.env.LEAF_THEME or ""):lower()
  if hint == "light" or hint == "dark" then
    return nil, hint == "light"
  end
  local t = theme()
  if inside_rex() then
    -- Another machine's Rex app shows the pane, and the terminal answers
    -- with its theme once it claims the pane (`pushed`).
    if M.background then
      if t then
        return t, M.is_light(t.background)
      end
      return nil, M.is_light(M.background)
    end
    return nil, M.scheme_light or false
  end
  if M.scheme_light ~= nil then
    return t, M.scheme_light
  end
  if t then
    return t, M.is_light(t.background)
  end
  return nil, M.background ~= nil and M.is_light(M.background)
end

--- scheme.rs `Colors::readable`.
local function readable(slot, on_light, on_dark)
  local t, light = M.colors()
  if t then
    local color = t[slot]
    if M.is_light(color) == light then
      color = mix(color, light and { 0, 0, 0 } or { 255, 255, 255 }, 0.4)
    end
    return M.hex(color)
  end
  return light and on_light or on_dark
end

function M.heading_color()
  return readable("blue", "Blue", "LightBlue")
end

--- A leaf color as Neovim highlight fields.
function M.resolve(color)
  if color == nil then
    return nil, nil
  end
  if color:sub(1, 1) == "#" then
    return color, nil
  end
  local index = color:sub(1, 1) == "i" and tonumber(color:sub(2)) or NAMED[color]
  local rgb = M.ansi[index]
  return rgb and M.hex(rgb) or nil, index
end

--- Asks for the background, cursor and palette in one round trip, as
--- theme.rs `Theme::query` does. Calls `done` once the replies are in.
function M.query(done)
  local request = { "\27]11;?\27\\", "\27]12;?\27\\" }
  for index = 0, 15 do
    request[#request + 1] = string.format("\27]4;%d;?\27\\", index)
  end
  -- Images need the ink (viewer.rs `ink`) and the size of a cell.
  request[#request + 1] = "\27]10;?\27\\"
  request[#request + 1] = "\27[16t"
  request[#request + 1] = "\27[?996n"
  local group = vim.api.nvim_create_augroup("leaf.theme", { clear = true })
  local finished = false
  local function finish()
    if finished then
      return
    end
    finished = true
    pcall(vim.api.nvim_del_augroup_by_id, group)
    done()
  end
  vim.api.nvim_create_autocmd("TermResponse", {
    group = group,
    callback = function(ev)
      on_reply(ev.data.sequence or "")
      if M.ansi[15] and M.foreground and M.cell then
        vim.schedule(finish)
      end
    end,
  })
  -- A terminal that doesn't answer leaves leaf's ANSI fallback colors.
  vim.defer_fn(finish, 300)
  vim.api.nvim_ui_send(table.concat(request))
end

return M
