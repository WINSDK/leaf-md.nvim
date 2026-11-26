-- The reader window: the page laid out by render.lua, placed the way leaf
-- src/viewer.rs `draw` places it, with leaf's footer.
local document = require("leaf.document")
local render = require("leaf.render")
local S = require("leaf.style")
local theme = require("leaf.theme")
local util = require("leaf.util")

local M = {}

-- viewer.rs and config.rs constants.
local DEFAULT_MAX_WIDTH = 76
local FOOTER_ROWS = 3
local PREFIX = 1

M.config = {
  max_width = DEFAULT_MAX_WIDTH,
}

local ns = vim.api.nvim_create_namespace("leaf")
local groups = {}

local function hl_group(style)
  local key = S.key(style)
  if groups[key] then
    return groups[key]
  end
  local name = "LeafStyle" .. vim.tbl_count(groups)
  groups[key] = name
  return name
end

--- (Re)defines every style's group, after the palette is known.
local function define_groups()
  for key, name in pairs(groups) do
    local fg, add = key:match("^([^/]*)/[^/]*/(%d+)$")
    local style = { fg = fg ~= "" and fg or nil, add = tonumber(add), sub = 0 }
    local gui, cterm = theme.resolve(style.fg)
    vim.api.nvim_set_hl(0, name, {
      fg = gui,
      ctermfg = cterm,
      bold = S.has(style, S.BOLD) or nil,
      italic = S.has(style, S.ITALIC) or nil,
      underline = S.has(style, S.UNDERLINED) or nil,
      strikethrough = S.has(style, S.CROSSED_OUT) or nil,
      dim = S.has(style, S.DIM) or nil,
      reverse = S.has(style, S.REVERSED) or nil,
    })
  end
  -- leaf leaves cells in the terminal's own colors; Neovim fills them with
  -- the colorscheme's, so the reader takes the terminal's.
  vim.api.nvim_set_hl(0, "LeafNormal", {
    fg = theme.foreground and theme.hex(theme.foreground) or "NONE",
    bg = theme.background and theme.hex(theme.background) or "NONE",
  })
  vim.api.nvim_set_hl(0, "LeafDim", (function()
    local gui, cterm = theme.resolve(render.DIM)
    return { fg = gui, ctermfg = cterm }
  end)())
end

--- One screen row of cells from a laid row, as viewer.rs `draw_row` sets
--- them: each character in its cell, cut at the column's right edge.
local function draw_row(row, left, right, width)
  local cells = {}
  for _, seg in ipairs(row.segs) do
    local x = left + seg.x
    for _, ch in ipairs(util.chars(seg.text)) do
      if x >= right then
        break
      end
      local w = render.char_width(ch)
      cells[x] = { ch, seg.style }
      for k = 1, w - 1 do
        cells[x + k] = false
      end
      x = x + (w > 0 and w or 0)
    end
  end
  -- Cells to a string, and highlight ranges by byte.
  local parts, marks = {}, {}
  local byte = 0
  local last = -1
  for x in pairs(cells) do
    last = math.max(last, x)
  end
  for x = 0, math.min(last, width - 1) do
    local cell = cells[x]
    if cell then
      local ch, style = cell[1], cell[2]
      if not S.eq(style, S.DEFAULT) then
        local prev = marks[#marks]
        local group = hl_group(style)
        if prev and prev[2] == byte and prev[3] == group then
          prev[2] = byte + #ch
        else
          marks[#marks + 1] = { byte, byte + #ch, group }
        end
      end
      parts[#parts + 1] = ch
      byte = byte + #ch
    elseif cell == nil then
      parts[#parts + 1] = " "
      byte = byte + 1
    end
  end
  return table.concat(parts), marks
end

local function source_text(state)
  local lines = vim.api.nvim_buf_get_lines(state.source, 0, -1, false)
  local text = table.concat(lines, "\n")
  if vim.bo[state.source].eol and #lines > 0 then
    text = text .. "\n"
  end
  return text
end

--- viewer.rs `scrolled`: how far down the document the screen is.
local function footer_text(state, topline)
  local height = state.height
  local view = math.max(state.screen_height - FOOTER_ROWS, 1)
  local max = math.max(height - view, 0)
  local offset = topline - 1
  local percent = max == 0 and 100 or math.floor(offset * 100 / max)
  return percent .. "%"
end

local function draw_footer(state)
  if not (state.footer_win and vim.api.nvim_win_is_valid(state.footer_win)) then
    return
  end
  local width = state.screen_width
  local text = footer_text(state, vim.fn.line("w0", state.win))
  local w = vim.fn.strdisplaywidth(text)
  local pad = math.floor(math.max(width - w, 0) / 2)
  local line = string.rep(" ", pad) .. text
  vim.bo[state.footer_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.footer_buf, 0, -1, false, { "", line, "" })
  vim.bo[state.footer_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.footer_buf, ns, 0, -1)
  vim.api.nvim_buf_set_extmark(state.footer_buf, ns, 1, pad, { end_col = #line, hl_group = "LeafDim" })
end

local function place_footer(state)
  local cfg = {
    relative = "win",
    win = state.win,
    row = state.screen_height - FOOTER_ROWS,
    col = 0,
    width = state.screen_width,
    height = FOOTER_ROWS,
    style = "minimal",
    focusable = false,
    zindex = 10,
  }
  if state.footer_win and vim.api.nvim_win_is_valid(state.footer_win) then
    vim.api.nvim_win_set_config(state.footer_win, cfg)
  else
    cfg.noautocmd = true
    state.footer_win = vim.api.nvim_open_win(state.footer_buf, false, cfg)
    vim.wo[state.footer_win].winhighlight = "Normal:LeafNormal,NormalFloat:LeafNormal"
  end
end

--- Lays the page out for the window's size and writes it to the buffer.
function M.draw(state)
  if not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local width = vim.api.nvim_win_get_width(state.win)
  local height = vim.api.nvim_win_get_height(state.win)
  state.screen_width, state.screen_height = width, height
  local room = math.max(width - 4, 0)
  local column = math.max(math.min(M.config.max_width, room), 1)
  local left = math.floor((width - column) / 2)

  local markdown = document.from_bytes(source_text(state))
  local laid = render.layout(markdown, column, {
    colors = render.uniform(theme.heading_color()),
  })
  state.laid = laid

  local lines, all_marks = {}, {}
  for _ = 1, PREFIX do
    lines[#lines + 1] = ""
  end
  for _, row in ipairs(laid.rows) do
    local line, marks = draw_row(row, left, left + column, width)
    lines[#lines + 1] = line
    all_marks[#lines] = marks
  end
  local blank = markdown == ""
  state.height = PREFIX + math.max(#laid.rows, blank and 3 or 0)
  if blank then
    while #lines < PREFIX + 2 do
      lines[#lines + 1] = ""
    end
    local label = "blank page"
    lines[PREFIX + 2] = string.rep(" ", left + math.floor(math.max(column - 10, 0) / 2)) .. label
  end

  define_groups()
  local buf = state.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for lnum, marks in pairs(all_marks) do
    for _, m in ipairs(marks) do
      vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, m[1], { end_col = m[2], hl_group = m[3] })
    end
  end
  if blank then
    local line = lines[PREFIX + 2]
    vim.api.nvim_buf_set_extmark(buf, ns, PREFIX + 1, #line - 10, { end_col = #line, hl_group = "LeafDim" })
  end
  place_footer(state)
  M.clamp(state)
  draw_footer(state)
end

--- viewer.rs keeps the end of the document at the bottom of the view.
function M.clamp(state)
  if not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local view = math.max(state.screen_height - FOOTER_ROWS, 1)
  local max_top = math.max(state.height - view, 0) + 1
  local top = vim.fn.line("w0", state.win)
  if top > max_top then
    vim.api.nvim_win_call(state.win, function()
      vim.fn.winrestview({ topline = max_top, lnum = math.max(max_top, vim.fn.line(".")) })
    end)
  end
end

local function set_window_options(win)
  local wo = vim.wo[win][0]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.foldenable = false
  wo.statuscolumn = ""
  wo.list = false
  wo.wrap = false
  wo.spell = false
  wo.cursorline = false
  wo.cursorcolumn = false
  wo.colorcolumn = ""
  wo.conceallevel = 0
  wo.scrolloff = 0
  wo.sidescrolloff = 0
  wo.winbar = ""
  wo.fillchars = "eob: "
  wo.winhighlight = "Normal:LeafNormal,EndOfBuffer:LeafNormal,NormalNC:LeafNormal"
end

local function scroll(state, delta)
  local view = vim.fn.winsaveview()
  local maxtop = math.max(state.height - math.max(state.screen_height - FOOTER_ROWS, 1), 0) + 1
  local top = math.max(1, math.min(view.topline + delta, maxtop))
  vim.fn.winrestview({ topline = top, lnum = top })
  draw_footer(state)
end

local function set_keys(state)
  local buf = state.buf
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map("j", function()
    scroll(state, vim.v.count1)
  end)
  map("k", function()
    scroll(state, -vim.v.count1)
  end)
  map("<Down>", function()
    scroll(state, vim.v.count1)
  end)
  map("<Up>", function()
    scroll(state, -vim.v.count1)
  end)
  map("<C-e>", function()
    scroll(state, vim.v.count1)
  end)
  map("<C-y>", function()
    scroll(state, -vim.v.count1)
  end)
  map("<C-d>", function()
    scroll(state, math.floor((state.screen_height - FOOTER_ROWS) / 2))
  end)
  map("<C-u>", function()
    scroll(state, -math.floor((state.screen_height - FOOTER_ROWS) / 2))
  end)
  map("gg", function()
    scroll(state, -math.huge)
  end)
  map("G", function()
    scroll(state, math.huge)
  end)
  map("q", function()
    M.close(state)
  end)
end

function M.close(state)
  if state.footer_win and vim.api.nvim_win_is_valid(state.footer_win) then
    vim.api.nvim_win_close(state.footer_win, true)
  end
  pcall(vim.api.nvim_del_augroup_by_id, state.group)
  if vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_buf_is_valid(state.source) then
    vim.api.nvim_win_set_buf(state.win, state.source)
    for name, value in pairs(state.saved) do
      vim.wo[state.win][name] = value
    end
  end
  if vim.api.nvim_buf_is_valid(state.buf) then
    vim.api.nvim_buf_delete(state.buf, { force = true })
  end
end

local SAVED = {
  "number",
  "relativenumber",
  "signcolumn",
  "foldcolumn",
  "foldenable",
  "statuscolumn",
  "list",
  "wrap",
  "spell",
  "cursorline",
  "cursorcolumn",
  "colorcolumn",
  "conceallevel",
  "scrolloff",
  "sidescrolloff",
  "winbar",
  "fillchars",
  "winhighlight",
}

--- Turns the current window into the reader for the current buffer.
function M.open()
  local win = vim.api.nvim_get_current_win()
  local source = vim.api.nvim_get_current_buf()
  local state = { win = win, source = source, saved = {} }
  for _, name in ipairs(SAVED) do
    state.saved[name] = vim.wo[win][name]
  end
  state.buf = vim.api.nvim_create_buf(false, true)
  local name = vim.api.nvim_buf_get_name(source)
  pcall(vim.api.nvim_buf_set_name, state.buf, "leaf://" .. (name ~= "" and name or tostring(source)))
  vim.bo[state.buf].bufhidden = "wipe"
  vim.bo[state.buf].filetype = "leaf"
  state.footer_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.footer_buf].bufhidden = "wipe"
  vim.api.nvim_win_set_buf(win, state.buf)
  set_window_options(win)
  set_keys(state)

  state.group = vim.api.nvim_create_augroup("leaf.viewer." .. state.buf, { clear = true })
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = state.group,
    callback = function()
      if
        vim.api.nvim_win_is_valid(state.win)
        and (
          vim.api.nvim_win_get_width(state.win) ~= state.screen_width
          or vim.api.nvim_win_get_height(state.win) ~= state.screen_height
        )
      then
        M.draw(state)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = state.group,
    callback = function()
      M.clamp(state)
      draw_footer(state)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWritePost", "TextChanged" }, {
    group = state.group,
    buffer = source,
    callback = function()
      M.draw(state)
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = state.group,
    buffer = state.buf,
    callback = function()
      if state.footer_win and vim.api.nvim_win_is_valid(state.footer_win) then
        vim.api.nvim_win_close(state.footer_win, true)
      end
      pcall(vim.api.nvim_del_augroup_by_id, state.group)
    end,
  })

  M.draw(state)
  theme.query(function()
    if vim.api.nvim_buf_is_valid(state.buf) then
      M.draw(state)
    end
  end)
  return state
end

return M
