-- The reader window: the page laid out by render.lua, placed the way leaf
-- src/viewer.rs `draw` places it, with leaf's footer.
local document = require("leaf.document")
local core = require("leaf.core")
local follow = require("leaf.follow")
local images = require("leaf.images")
local render = require("leaf.render")
local S = require("leaf.style")
local theme = require("leaf.theme")
local util = require("leaf.util")

local M = {}

-- The open readers, by reader buffer.
M.readers = {}

-- viewer.rs and config.rs constants, but for the column width: leaf's is 76.
local DEFAULT_MAX_WIDTH = 90
local FOOTER_ROWS = 3
local PREFIX = 1

M.config = {
  max_width = DEFAULT_MAX_WIDTH,
  -- Math, Mermaid diagrams and pictures, drawn with Kitty graphics. Off, math
  -- shows its TeX and pictures are left out, as when leaf can't draw them.
  images = true,
  -- Milliseconds without a key in Insert mode before the reader redraws.
  typing_pause = 50,
  -- Not in leaf: a reading cursor, a block in the margin on one row. `j` and
  -- `k` move it; the page scrolls to keep it seen.
  cursor = true,
}

-- viewer.rs `FALLBACK_INK` and `FALLBACK_PAPER`.
local FALLBACK_INK = { 220, 220, 220 }
local FALLBACK_PAPER = { 30, 30, 30 }

local ns = vim.api.nvim_create_namespace("leaf")
local groups, styles = {}, {}
-- Defined with the figures, below `draw`, which calls them.
local draw_figures, redraw_figures, clear_figures
local reveal_blocks
-- Defined with scrolling, below `draw`, which calls it.
local reveal

local function free_stale(state)
  for _, image in ipairs(state.stale) do
    if image then
      images.free(image)
    end
  end
  state.stale = {}
end

local function hl_group(style)
  local key = S.key(style)
  if not groups[key] then
    groups[key] = "LeafStyle" .. vim.tbl_count(groups)
    styles[key] = style
  end
  return groups[key]
end

--- The color Neovim draws its Normal mode cursor in: the group 'guicursor'
--- names, or else the terminal's own cursor color.
local function cursor_color()
  for part in vim.o.guicursor:gmatch("[^,]+") do
    local modes, args = part:match("^([^:]+):(.*)$")
    if modes and vim.list_contains(vim.split(modes, "-"), "n") then
      for _, arg in ipairs(vim.split(args, "-")) do
        local group = arg:match("^([%w_]+)") or ""
        if not (group:match("^block") or group:match("^hor") or group:match("^ver") or group:match("^blink")) then
          local hl = vim.api.nvim_get_hl(0, { name = group, link = false })
          local color = hl.reverse and hl.fg or hl.bg
          if color then
            return string.format("#%06x", color)
          end
        end
      end
    end
  end
  if theme.cursor then
    return theme.hex(theme.cursor)
  end
  return theme.foreground and theme.hex(theme.foreground) or nil
end

--- (Re)defines every style's group, once the palette is known.
local function define_groups()
  for key, name in pairs(groups) do
    local style = styles[key]
    local fg, ctermfg = theme.resolve(style.fg)
    local bg, ctermbg = theme.resolve(style.bg)
    vim.api.nvim_set_hl(0, name, {
      fg = fg,
      ctermfg = ctermfg,
      bg = bg,
      ctermbg = ctermbg,
      bold = S.has(style, S.BOLD) or nil,
      italic = S.has(style, S.ITALIC) or nil,
      underline = S.has(style, S.UNDERLINED) or nil,
      strikethrough = S.has(style, S.CROSSED_OUT) or nil,
      dim = S.has(style, S.DIM) or nil,
      reverse = S.has(style, S.REVERSED) or nil,
    })
  end
  local fg, ctermfg = theme.resolve(render.DIM)
  vim.api.nvim_set_hl(0, "LeafDim", { fg = fg, ctermfg = ctermfg })
  -- The reader draws its own selection, the way leaf marks it.
  vim.api.nvim_set_hl(0, "LeafNoVisual", {})
  -- Visual mode marks text as Neovim does. The window maps Visual itself to
  -- nothing, so the reader's own marks don't cover the margin. In the reader
  -- window that map also applies through `link = false`, so links are
  -- followed here.
  local visual = vim.api.nvim_get_hl(0, { name = "Visual" })
  for _ = 1, 10 do
    if not visual.link then break end
    visual = vim.api.nvim_get_hl(0, { name = visual.link })
  end
  vim.api.nvim_set_hl(0, "LeafVisual", visual)
  vim.api.nvim_set_hl(0, "LeafCursor", { fg = cursor_color() })
end

--- viewer.rs `SELECTION`: selected text sits on color 8 in the text color.
local SELECTION = "i8"
--- Not in leaf: a link under the mouse, in the cyan leaf's colorful links use.
local HOVER = "i14"

--- One screen row from a laid row, as viewer.rs `draw_row` sets it: each
--- character in its cell, cut at the column's right edge. Returns the line
--- and its drawn cells: byte range, style and page-text offset.
local function draw_row(row, left, right, width)
  local cells = {}
  for _, seg in ipairs(row.segs) do
    local x = left + seg.x
    for n, ch in ipairs(util.chars(seg.text)) do
      if x >= right then
        break
      end
      local w = render.char_width(ch)
      cells[x] = { ch = ch, style = seg.style, offset = seg.offset and seg.offset + n - 1 }
      for k = 1, w - 1 do
        cells[x + k] = false
      end
      x = x + (w > 0 and w or 0)
    end
  end
  local parts, drawn = {}, {}
  local byte = 0
  local last = -1
  for x in pairs(cells) do
    last = math.max(last, x)
  end
  for x = 0, math.min(last, width - 1) do
    local cell = cells[x]
    if cell then
      drawn[#drawn + 1] = { from = byte, to = byte + #cell.ch, style = cell.style, offset = cell.offset }
      parts[#parts + 1] = cell.ch
      byte = byte + #cell.ch
    elseif cell == nil then
      parts[#parts + 1] = " "
      byte = byte + 1
    end
  end
  return table.concat(parts), drawn
end

--- The page's highlights: each cell's style, selected cells marked as
--- viewer.rs `Marks::style` marks them.
--- Marks Visual mode the way Neovim does: every cell from one end to the
--- other, with one cell on a blank row. Marks start at the column, as the
--- margin isn't text.
local function mark_visual(state)
  local a, h = vim.fn.getpos("v"), vim.fn.getpos(".")
  if a[2] > h[2] or (a[2] == h[2] and a[3] > h[3]) then
    a, h = h, a
  end
  local linewise = vim.fn.mode() == "V"
  local left = state.left or 0
  local lines = vim.api.nvim_buf_get_lines(state.buf, a[2] - 1, h[2], false)
  for i, line in ipairs(lines) do
    local lnum = a[2] + i - 1
    local from, to = left, #line
    if not linewise and lnum == a[2] then
      from = math.max(a[3] - 1, left)
    end
    if not linewise and lnum == h[2] then
      to = h[3] - 1 + #vim.fn.strcharpart(line:sub(h[3]), 0, 1)
    end
    if line:find("^%s*$") then
      from, to = left, left + 1
    end
    if from < to then
      vim.api.nvim_buf_set_extmark(state.buf, ns, lnum - 1, from, {
        end_col = math.min(to, #line),
        hl_group = "LeafVisual",
        priority = 5000,
      })
    end
  end
end

local function apply_marks(state)
  local buf = state.buf
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  -- Visual mode has Neovim's marks; a drag marks cells the way leaf does.
  local visual = state.selection and state.selection.visual
  local from, to = M.selection_range(state)
  if visual then
    from = nil
    mark_visual(state)
  end
  for lnum, drawn in pairs(state.cells) do
    local run
    local function flush()
      if run then
        vim.api.nvim_buf_set_extmark(buf, ns, lnum - 1, run.from, { end_col = run.to, hl_group = run.group })
        run = nil
      end
    end
    for _, cell in ipairs(drawn) do
      local style = cell.style
      if from and cell.offset and cell.offset >= from and cell.offset < to then
        style = { bg = SELECTION, add = style.add, sub = style.sub }
      end
      local hover = state.hover
      if hover and cell.offset and cell.offset >= hover[1] and cell.offset < hover[2] then
        style = S.add(S.fg(style, HOVER), S.BOLD + S.UNDERLINED)
      end
      if S.eq(style, S.DEFAULT) then
        flush()
      else
        local group = hl_group(style)
        if run and run.to == cell.from and run.group == group then
          run.to = cell.to
        else
          flush()
          run = { from = cell.from, to = cell.to, group = group }
        end
      end
    end
    flush()
  end
  if state.blank_line then
    local line = state.blank_line
    vim.api.nvim_buf_set_extmark(buf, ns, PREFIX + 1, #line - 10, { end_col = #line, hl_group = "LeafDim" })
  end
  define_groups()
end

local cursor_ns = vim.api.nvim_create_namespace("leaf.cursor")

--- The reading cursor on the window cursor's row: a block the size of
--- Neovim's cursor in the margin, outside the column, where images can't cover it.
--- It shows only while the reader has focus, as Neovim's own cursor does.
local function draw_cursor(state)
  vim.api.nvim_buf_clear_namespace(state.buf, cursor_ns, 0, -1)
  local focused = vim.api.nvim_get_current_win() == state.win
  -- In Visual mode the terminal's own cursor shows the moving end instead.
  local visual = vim.fn.mode():match("^[vV\22]") ~= nil
  if not (M.config.cursor and focused and not visual and state.left and state.left >= 2) then
    return
  end
  local row = vim.api.nvim_win_get_cursor(state.win)[1] - 1
  vim.api.nvim_buf_set_extmark(state.buf, cursor_ns, row, 0, {
    virt_text = { { "█", "LeafCursor" } },
    virt_text_pos = "overlay",
    virt_text_win_col = state.left - 2,
  })
end

--- The file's bytes as leaf reads them, or the buffer's text while it has
--- unsaved changes.
local function source_text(state)
  local path = vim.api.nvim_buf_get_name(state.source)
  if not vim.bo[state.source].modified and path ~= "" then
    local file = io.open(path, "rb")
    if file then
      local bytes = file:read("*a")
      file:close()
      return bytes
    end
  end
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
  -- Past the end only while Visual mode shows a block's Markdown.
  local percent = max == 0 and 100 or math.min(math.floor(offset * 100 / max), 100)
  return percent .. "%"
end

local function draw_footer(state)
  if not (state.footer_win and vim.api.nvim_win_is_valid(state.footer_win)) then
    return
  end
  local width = state.screen_width
  local text = footer_text(state, vim.fn.line("w0", state.win))
  if state.notice then
    text = text .. " · " .. state.notice
  elseif state.hover then
    text = text .. " · " .. (state.hover[3].kind == "Note" and "[[" .. state.hover[3].dest .. "]]" or state.hover[3].dest)
  end
  local w = vim.fn.strdisplaywidth(text)
  -- ratatui's Alignment::Center halves each width on its own.
  local pad = math.max(math.floor(width / 2) - math.floor(w / 2), 0)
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
    vim.wo[state.footer_win].winhighlight = "NormalFloat:Normal"
    vim.wo[state.footer_win].wrap = false
  end
end

--- viewer.rs `first_text_anchor`: the first page-text offset drawn from row `top`.
local function first_anchor(laid, top)
  for r = top + 1, #laid.rows do
    for _, seg in ipairs(laid.rows[r].segs) do
      if seg.offset then
        return seg.offset
      end
    end
  end
  return #laid.text
end

--- viewer.rs `scroll_to_anchor`: the offset that puts `anchor` at the top.
local function anchor_offset(laid, anchor, offset)
  local row = #laid.rows
  for r, line in ipairs(laid.rows) do
    local holds = false
    for _, seg in ipairs(line.segs) do
      if seg.offset and seg.offset + #util.chars(seg.text) > anchor then
        holds = true
        break
      end
    end
    if holds then
      row = r - 1
      break
    end
  end
  return row + (row == 0 and math.min(offset, PREFIX) or PREFIX)
end

--- Each laid row as it looks, its figures included, to compare two layouts.
local function looks(laid)
  local rows = {}
  for i, row in ipairs(laid.rows) do
    local parts = {}
    for _, seg in ipairs(row.segs) do
      parts[#parts + 1] = seg.x .. "\0" .. seg.text .. "\0" .. S.key(seg.style)
    end
    rows[i] = table.concat(parts, "\1")
  end
  for _, figure in ipairs(laid.figures) do
    local mark = "\2" .. figure.href .. "\0" .. figure.cols .. "\0" .. figure.rows
    for i = figure.top + 1, figure.top + figure.rows do
      rows[i] = (rows[i] or "") .. mark
    end
  end
  return rows
end

--- The rows of `new` (0-based, first and last) that differ from `old`: what
--- is left once the rows the two share at the start and at the end are
--- trimmed. Nil when nothing differs.
local function changed_rows(old, new)
  local first = 0
  while first < #old and first < #new and old[first + 1] == new[first + 1] do
    first = first + 1
  end
  if first == #old and first == #new then
    return nil
  end
  local old_end, new_end = #old, #new
  while old_end > first and new_end > first and old[old_end] == new[new_end] do
    old_end, new_end = old_end - 1, new_end - 1
  end
  return first, math.max(new_end - 1, first)
end

--- Lays the page out for the window's size and writes it to the buffer.
--- `hold` keeps the text read at the top, as leaf does when images arrive.
--- `follow` (not in leaf) scrolls to the rows an edit of the source changed.
function M.draw(state, hold, follow)
  if not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local width = vim.api.nvim_win_get_width(state.win)
  local height = vim.api.nvim_win_get_height(state.win)
  state.screen_width, state.screen_height = width, height
  local room = math.max(width - 4, 0)
  local wanted = state.reading_width or M.config.max_width
  local column = math.max(wanted == "fit" and room or math.min(wanted, room), 1)
  state.column = column
  local left = math.floor((width - column) / 2)

  -- A new width keeps the text read at the top, as viewer.rs `hold_anchor` does.
  local anchor, old_offset
  if state.laid and (hold or column ~= state.laid_width) and vim.api.nvim_win_is_valid(state.win) then
    old_offset = vim.fn.line("w0", state.win) - 1
    anchor = first_anchor(state.laid, math.max(old_offset - PREFIX, 0))
  end
  state.laid_width = column

  local markdown = document.from_bytes(source_text(state))
  local image_sizes
  if state.doc then
    core.doc_close(state.doc)
    state.doc = nil
  end
  if M.config.images then
    local path = vim.api.nvim_buf_get_name(state.source)
    local dir = path ~= "" and vim.fs.dirname(vim.fn.fnamemodify(path, ":p")) or vim.fn.getcwd()
    state.doc, markdown = core.doc_open(markdown, dir, true)
    local doc = state.doc
    image_sizes = function(href)
      local size = core.image_size(doc, href)
      return size and { pixels = size } or nil
    end
  end
  local doc = state.doc
  local laid = render.layout(markdown, column, {
    colors = render.uniform(theme.heading_color()),
    image_sizes = image_sizes,
    cell = theme.cell,
    revealed = state.revealed,
    -- The core rewrote images and diagrams; revealed blocks show what the
    -- Markdown had.
    original = function(href)
      local source = doc and core.doc_source(doc, href) or ""
      return source ~= "" and source or nil
    end,
  })
  state.laid = laid
  local old_looks = state.looks
  state.looks = looks(laid)

  state.left = left
  local lines, cells = {}, {}
  for _ = 1, PREFIX do
    lines[#lines + 1] = ""
  end
  for _, row in ipairs(laid.rows) do
    local line, drawn = draw_row(row, left, left + column, width)
    lines[#lines + 1] = line
    cells[#lines] = drawn
  end
  state.cells = cells
  state.blank_line = nil
  local blank = markdown == ""
  state.height = PREFIX + math.max(#laid.rows, blank and 3 or 0)
  if blank then
    while #lines < PREFIX + 2 do
      lines[#lines + 1] = ""
    end
    local label = "blank page"
    lines[PREFIX + 2] = string.rep(" ", left + math.floor(math.max(column - 10, 0) / 2)) .. label
    state.blank_line = lines[PREFIX + 2]
  end

  -- A blank row reaches one cell into the column: there Neovim puts the
  -- cursor, and Visual mode its one marked cell.
  for i, line in ipairs(lines) do
    if #line <= left then
      lines[i] = string.rep(" ", left + 1)
    end
  end
  local buf = state.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  apply_marks(state)
  place_footer(state)
  if anchor then
    local offset = math.min(anchor_offset(laid, anchor, old_offset), state.height - 1)
    vim.api.nvim_win_call(state.win, function()
      vim.fn.winrestview({ topline = offset + 1, lnum = offset + 1 })
    end)
  end
  M.clamp(state)
  if follow and old_looks then
    local first, last = changed_rows(old_looks, state.looks)
    if first then
      reveal(state, first, last)
    end
  end
  draw_footer(state)
  draw_cursor(state)
  -- A new layout draws every figure again. The old ones stay until the new
  -- ones replace them, so the page does not flash empty while typing.
  for _, image in pairs(state.uploads) do
    state.stale[#state.stale + 1] = image
  end
  state.uploads = {}
  redraw_figures(state)
end

-- Downloads by URL: "loading", then "done". Shared, as leaf's are per run.
local remote = {}

--- viewer.rs `render_figure` for a web image: download it, then lay the
--- page out again at its size, keeping the text read at the top.
local function fetch(state, url)
  remote[url] = "loading"
  vim.system(
    { "curl", "-sfL", "--max-filesize", tostring(64 * 1024 * 1024), "-A", "Mozilla/5.0 (leaf reader)", url },
    { text = false },
    function(out)
      vim.schedule(function()
        core.remote(url, out.code == 0 and out.stdout or nil)
        remote[url] = "done"
        if vim.api.nvim_buf_is_valid(state.buf) then
          M.draw(state, true)
        end
      end)
    end
  )
end

--- viewer.rs `draw_figures`: the figures on screen, uploaded once and
--- placed over their cells.
draw_figures = function(state)
  if not (state.doc and vim.api.nvim_win_is_valid(state.win)) then
    return
  end
  local cell = theme.cell or { 8, 16 }
  local ink = theme.foreground or FALLBACK_INK
  local paper = theme.background or FALLBACK_PAPER
  local top_line = vim.fn.line("w0", state.win)
  local view = math.max(state.screen_height - FOOTER_ROWS, 1)
  local win_top, win_left = unpack(vim.fn.win_screenpos(state.win))
  local wanted, used = {}, {}
  for _, figure in ipairs(state.laid.figures) do
    local top = PREFIX + figure.top
    local first_y, last_y
    for y = 0, view - 1 do
      local row = top_line - 1 + y
      if row < state.height and row >= top and row < top + figure.rows then
        first_y = first_y or y
        last_y = y
      end
    end
    local cols = math.min(figure.cols, math.max(state.column - figure.x, 0))
    if first_y and cols > 0 then
      local from = top_line - 1 + first_y - top
      local to = from + (last_y - first_y + 1)
      local overflow = figure.cols - cols
      local left = math.max(0, math.min(math.floor(overflow / 2), overflow))
      local key = table.concat({ figure.href, figure.cols, from, to, left, cols }, "\0")
      if figure.href:match("^https?://") and not remote[figure.href] then
        fetch(state, figure.href)
      end
      local image = state.uploads[key]
      if image == nil and remote[figure.href] ~= "loading" then
        local upload = core.figure(state.doc, {
          figure.href, figure.cols, figure.rows, from, to, left, cols,
          cell[1], cell[2], ink, paper,
        })
        image = upload and images.upload(upload) or false
        state.uploads[key] = image
      end
      if image ~= nil then
        used[key] = true
      end
      if image then
        local x = state.left + figure.x + math.floor(math.max(cols - image.cols, 0) / 2)
        local height = math.min(image.rows, to - from)
        -- A figure cut off at the top sits against the bottom of its visible rows.
        local y = from > 0 and last_y + 1 - height or first_y
        wanted[#wanted + 1] = {
          image = image,
          x = win_left - 1 + x,
          y = win_top - 1 + y,
          width = image.cols,
          height = height,
        }
      end
    end
  end
  images.flush(state.placed, wanted)
  free_stale(state)
  for key, image in pairs(state.uploads) do
    if not used[key] then
      if image then
        images.free(image)
      end
      state.uploads[key] = nil
    end
  end
end

--- Places the figures once Neovim has drawn the text that moved them.
redraw_figures = function(state)
  vim.schedule(function()
    if vim.api.nvim_buf_is_valid(state.buf) then
      vim.cmd.redraw()
      draw_figures(state)
    end
  end)
end

clear_figures = function(state)
  images.flush(state.placed, {})
  free_stale(state)
  for _, image in pairs(state.uploads) do
    if image then
      images.free(image)
    end
  end
  state.uploads = {}
end

--- viewer.rs keeps the end of the document at the bottom of the view.
function M.clamp(state)
  -- Not while Visual mode shows a block's Markdown: a shorter page then
  -- brings rows up from below, and what is above stays where it was.
  if not vim.api.nvim_win_is_valid(state.win) or next(state.revealed or {}) then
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
  wo.winhighlight = "Visual:LeafNoVisual"
end

local function view_height(state)
  return math.max(state.screen_height - FOOTER_ROWS, 1)
end

--- Puts the view at `top` and the window cursor on `lnum`, then draws what
--- moved with them.
local function show(state, top, lnum)
  vim.api.nvim_win_call(state.win, function()
    local want = vim.fn.winsaveview().curswant
    if vim.fn.mode():match("^[vV\22]") then
      -- Visual mode keeps the selection's column, as Neovim's scrolling does.
      vim.fn.winrestview({ topline = top, lnum = lnum })
      vim.cmd.normal({ (want + 1) .. "|", bang = true })
      vim.fn.winrestview({ curswant = want })
    else
      -- On the column's first cell, so Visual mode starts at the text.
      local col = state.left or 0
      vim.fn.winrestview({ topline = top, lnum = lnum, col = col, curswant = col })
    end
  end)
  draw_cursor(state)
  draw_footer(state)
  redraw_figures(state)
end

--- viewer.rs `scroll_by` in scroll mode, then `clamp_end`. With the reading
--- cursor, it stays on its row while that row is in view; `carry` moves it
--- with the page, as `<C-d>` does in Neovim.
local function scroll(state, delta, carry)
  local old = vim.fn.line("w0", state.win)
  local max_top = math.max(state.height - view_height(state), 0) + 1
  local top = math.max(1, math.min(old + delta, max_top))
  local lnum = top
  if M.config.cursor then
    lnum = vim.api.nvim_win_get_cursor(state.win)[1] + (carry and top - old or 0)
    local last = math.min(top + view_height(state) - 1, state.height)
    lnum = math.max(math.max(top, PREFIX + 1), math.min(lnum, last))
  end
  show(state, top, lnum)
end

--- Not in leaf: scrolls the least that shows laid rows `first` to `last`
--- (0-based), so an edit made out of view comes into it. Rows above the view
--- come in one row below its top, so a row of context stays above them; rows
--- below come in at its bottom, as far as that keeps their first row in view.
reveal = function(state, first, last)
  local view = view_height(state)
  local from = PREFIX + first + 1
  local to = math.min(PREFIX + last + 1, state.height)
  local top = vim.fn.line("w0", state.win)
  local new_top = top
  -- One row above the edit stays in view, as context.
  local above = from - 1
  if above < top then
    new_top = above
  elseif to > top + view - 1 then
    new_top = math.min(above, to - view + 1)
  end
  new_top = math.max(1, math.min(new_top, math.max(state.height - view, 0) + 1))
  if new_top == top then
    return
  end
  local lnum = new_top
  if M.config.cursor then
    lnum = vim.api.nvim_win_get_cursor(state.win)[1]
    lnum = math.max(math.max(new_top, PREFIX + 1), math.min(lnum, new_top + view - 1, state.height))
  end
  show(state, new_top, lnum)
end

--- `<C-d>` and `<C-u>` as Neovim has them: the page and the cursor move the
--- same rows, the cursor alone once the page can't. A count sets the rows for
--- later ones, as it sets 'scroll'.
local function half_page(state, direction)
  if vim.v.count > 0 then
    state.scroll = vim.v.count
  end
  local view = view_height(state)
  local rows = direction * (state.scroll or math.floor(view / 2))
  local max_top = math.max(state.height - view, 0) + 1
  local top = math.max(1, math.min(vim.fn.line("w0", state.win) + rows, max_top))
  local lnum = vim.api.nvim_win_get_cursor(state.win)[1] + rows
  lnum = math.max(math.max(top, PREFIX + 1), math.min(lnum, top + view - 1, state.height))
  show(state, top, lnum)
end

--- Moves the reading cursor `delta` rows, and the page only as far as it
--- takes to keep the cursor in view.
local function move_cursor(state, delta)
  local view = view_height(state)
  local lnum = vim.api.nvim_win_get_cursor(state.win)[1] + delta
  lnum = math.max(PREFIX + 1, math.min(lnum, state.height))
  local top = vim.fn.line("w0", state.win)
  -- On the first row the view starts at the top, padding row included.
  top = math.max(math.min(top, lnum > PREFIX + 1 and lnum or 1), lnum - view + 1)
  top = math.max(1, math.min(top, math.max(state.height - view, 0) + 1))
  show(state, top, lnum)
end

--- viewer.rs `screen_step`.
local function screen_step(state)
  return math.max(view_height(state) - 2, 1)
end

local MIN_WIDTH = 20
local WHEEL_STEP = 3
local WIDTH_STEP = 8

local function set_width(state, columns)
  state.reading_width = columns
  M.draw(state)
end

--- viewer.rs `hit`: the page-text offset at column `col` of the column
--- (0-based, from the column's left edge) on document row `row`.
local function hit(state, row, col)
  local laid = state.laid
  for i = math.max(row - PREFIX, 0), #laid.rows - 1 do
    local segs = {}
    for _, seg in ipairs(laid.rows[i + 1].segs) do
      if seg.offset then
        segs[#segs + 1] = seg
      end
    end
    local first, last = segs[1], segs[#segs]
    if first then
      -- A row below the one pointed at: its start.
      if i + PREFIX ~= row or col < first.x then
        return first.offset
      end
      for _, seg in ipairs(segs) do
        local sx = seg.x
        for n, ch in ipairs(util.chars(seg.text)) do
          local w = math.max(render.char_width(ch), 1)
          if col < sx + w then
            return seg.offset + n - 1
          end
          sx = sx + w
        end
      end
      return last.offset + #util.chars(last.text)
    end
  end
  return #laid.text
end

--- The selected page-text offsets, `from` up to `to`, or nil.
function M.selection_range(state)
  local sel = state.selection
  if not sel then
    return nil
  end
  if sel.anchor <= sel.head then
    return sel.anchor, sel.head
  end
  return sel.head, sel.anchor
end

--- viewer.rs `selected_text`.
local function selected_text(state)
  local from, to = M.selection_range(state)
  if not from then
    return ""
  end
  local text = state.laid.text
  from, to = math.min(from, #text), math.min(to, #text)
  if from >= to then
    return ""
  end
  return (table.concat(text, "", from + 1, to):gsub("\n+$", ""))
end

local function set_selection(state, selection)
  state.selection = selection
  apply_marks(state)
end

--- Copies the selection, as leaf does when a drag ends.
local function copy(state)
  local text = selected_text(state)
  if text == "" then
    set_selection(state, nil)
    return
  end
  vim.fn.setreg('"', text)
  pcall(vim.fn.setreg, "+", text)
end

--- The link drawn at page-text `offset`, and its span.
local function link_at(laid, offset)
  for _, span in ipairs(laid.links) do
    if offset >= span[1] and offset < span[2] then
      return span[3], span
    end
  end
end

--- viewer.rs `link_under`: the link drawn in the cell under the mouse.
local function link_under(state)
  local pos = vim.fn.getmousepos()
  local top, left = unpack(vim.fn.win_screenpos(state.win))
  local y, x = pos.screenrow - top, pos.screencol - left
  if y < 0 or y >= view_height(state) then
    return nil
  end
  local index = vim.fn.line("w0", state.win) - 1 + y - PREFIX
  local row = state.laid.rows[index + 1]
  local col = x - state.left
  if not row or col < 0 then
    return nil
  end
  for _, seg in ipairs(row.segs) do
    if seg.offset then
      local sx = seg.x
      for n, ch in ipairs(util.chars(seg.text)) do
        local w = math.max(render.char_width(ch), 1)
        if col >= sx and col < sx + w then
          return link_at(state.laid, seg.offset + n - 1)
        end
        sx = sx + w
      end
    end
  end
end

--- viewer.rs `follow_link`: the browser for the web, a new reader for a file.
local function follow_link(state, link)
  local kind, target = follow.resolve(link, vim.api.nvim_buf_get_name(state.source))
  if kind == "web" then
    local _, err = vim.ui.open(target)
    state.notice = err and ("couldn't open " .. target .. " (" .. err .. ")") or ("opened " .. target)
    draw_footer(state)
  elseif kind == "open" then
    M.go(state, target, "back")
  else
    state.notice = target
    draw_footer(state)
  end
end

--- Normal mode shows no text cursor, only the reading cursor's row, so the
--- hidden cursor stays at the start of the text: a motion such as `w` can't
--- move it out of sight, and `v` starts where the reading cursor shows.
local function to_text(state)
  local left = state.left or 0
  local view = vim.fn.winsaveview()
  if view.col ~= left or view.curswant ~= left then
    vim.fn.winrestview({ col = left, curswant = left })
  end
end

local function in_window(state)
  local pos = vim.fn.getmousepos()
  return pos.winid == state.win or pos.winid == state.footer_win
end

local function set_mouse(state)
  -- In Visual mode too: a click there starts a new selection, and a drag ends
  -- in Visual mode.
  local function map(lhs, fn)
    vim.keymap.set({ "n", "x" }, lhs, function()
      if not in_window(state) then
        vim.api.nvim_feedkeys(vim.keycode(lhs), "n", false)
        return
      end
      fn()
    end, { buffer = state.buf, silent = true })
  end
  -- Not leaf's drag: Neovim's own, which starts Visual mode, as in any
  -- other buffer. A click with no drag follows a link.
  local function native(lhs)
    -- Ahead of keys already waiting, so a fast click stays press, release.
    vim.api.nvim_feedkeys(vim.keycode(lhs), "ni", false)
  end
  map("<LeftMouse>", function()
    -- A drag starts where the press is, so the cursor stays there till release.
    state.pressed = true
    state.clicked = true
    native("<LeftMouse>")
  end)
  map("<LeftDrag>", function()
    state.clicked = false
    native("<LeftDrag>")
  end)
  -- viewer.rs `wheel`: the wheel scrolls the way leaf's does, stopping at the
  -- end instead of going past it and snapping back, which made images flicker.
  for lhs, step in pairs({ ["<ScrollWheelDown>"] = WHEEL_STEP, ["<ScrollWheelUp>"] = -WHEEL_STEP }) do
    vim.keymap.set({ "n", "x" }, lhs, function()
      if in_window(state) then
        scroll(state, step)
      else
        vim.api.nvim_feedkeys(vim.keycode(lhs), "n", false)
      end
    end, { buffer = state.buf, silent = true })
  end
  map("<LeftRelease>", function()
    native("<LeftRelease>")
    state.pressed = false
    vim.schedule(function()
      if vim.api.nvim_get_current_win() ~= state.win then
        return
      end
      local mode = vim.fn.mode()
      if mode == "n" then
        to_text(state)
      elseif mode == "v" or mode == "V" then
        reveal_blocks(state)
      end
    end)
    if state.clicked then
      state.clicked = false
      local link = link_under(state)
      if link then
        follow_link(state, link)
      end
    end
  end)
end

--- Visual mode selects the same text a drag over it would, ends included.
local function visual_selection(state)
  local mode = vim.fn.mode()
  local a, h = vim.fn.getpos("v"), vim.fn.getpos(".")
  -- `after` takes the cell past the character, as a drag ending there would.
  local function at(pos, edge, after)
    local lnum, byte = pos[2], pos[3]
    local line = vim.api.nvim_buf_get_lines(state.buf, lnum - 1, lnum, false)[1] or ""
    if edge == "start" then
      return hit(state, lnum - 1, 0)
    elseif edge == "end" then
      return hit(state, lnum - 1, math.huge)
    end
    local x = vim.fn.strdisplaywidth(line:sub(1, byte - 1))
    if after then
      local ch = vim.fn.strcharpart(line:sub(byte), 0, 1)
      x = x + math.max(vim.fn.strdisplaywidth(ch), 1)
    end
    return hit(state, lnum - 1, x - state.left)
  end
  local first, last = a, h
  if a[2] > h[2] or (a[2] == h[2] and a[3] > h[3]) then
    first, last = h, a
  end
  local from, to
  if mode == "V" then
    from = at(first, "start")
    to = at(last, "end")
  else
    from = at(first)
    to = at(last, nil, true)
  end
  return { anchor = from, head = math.max(to, from) }
end

-- leaf hides the terminal cursor; Neovim has no option for that, so the
-- reader asks the terminal while it has focus.
local hidden = false
local function hide_cursor(hide)
  if hide ~= hidden then
    hidden = hide
    vim.api.nvim_ui_send(hide and "\27[?25l" or "\27[?25h")
  end
end

local moving
local function sync_cursor()
  local reader = vim.bo.filetype == "leaf"
  -- Neovim shows its cursor in Visual mode, at the end that moves.
  local mode = vim.fn.mode()
  hide_cursor(reader and mode ~= "c" and not mode:match("^[vVsS\22\19]"))
  -- Hovering over links needs mouse moves, which Neovim only reports with
  -- 'mousemoveevent'; it is on only while a reader is in view, with focus or
  -- not, as beside the Markdown that :Vleaf opens it.
  reader = false
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "leaf" then
      reader = true
    end
  end
  if reader and moving == nil then
    moving = vim.o.mousemoveevent
    vim.o.mousemoveevent = true
  elseif not reader and moving ~= nil then
    vim.o.mousemoveevent = moving
    moving = nil
  end
end

vim.api.nvim_create_autocmd(
  { "WinEnter", "BufEnter", "WinLeave", "BufLeave", "CmdlineEnter", "CmdlineLeave", "VimResized", "FileType", "ModeChanged" },
  {
    group = vim.api.nvim_create_augroup("leaf.cursor", { clear = true }),
    callback = function()
      vim.schedule(sync_cursor)
    end,
  }
)
-- Not in leaf: a link under the mouse turns bold, and Ghostty shows a hand
-- pointer (OSC 22) over it. This watches every key rather than maps
-- <MouseMove>, so it works in any mode and while the source has focus.
local hovered
local mouse_move = vim.keycode("<MouseMove>")
vim.on_key(function(key)
  if key ~= mouse_move then
    return
  end
  vim.schedule(function()
    local pos = vim.fn.getmousepos()
    local state = vim.api.nvim_win_is_valid(pos.winid) and M.readers[vim.api.nvim_win_get_buf(pos.winid)] or nil
    if state and state.win ~= pos.winid then
      state = nil
    end
    local span = state and select(2, link_under(state)) or nil
    if hovered and not vim.api.nvim_buf_is_valid(hovered.buf) then
      hovered = nil
    end
    if hovered and hovered ~= state and hovered.hover then
      hovered.hover = nil
      apply_marks(hovered)
      draw_footer(hovered)
    end
    if state and span ~= state.hover then
      state.hover = span
      apply_marks(state)
      draw_footer(state)
    end
    local was = hovered and hovered.pointer
    if hovered then
      hovered.pointer = nil
    end
    hovered = state
    if state then
      state.pointer = span ~= nil
    end
    if (span ~= nil) ~= (was or false) then
      vim.api.nvim_ui_send(span and "\27]22;pointer\27\\" or "\27]22;default\27\\")
    end
  end)
end, vim.api.nvim_create_namespace("leaf.hover"))
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = "leaf.cursor",
  callback = function()
    hide_cursor(false)
  end,
})

--- A block with figures, a table or an H1 (drawn in block letters): Visual
--- mode shows its Markdown, so the selection and `y` take the Markdown, as it
--- would paste elsewhere.
local function revealable(state, block)
  if block.kind == "Table" or (block.kind == "Heading" and block.depth == 1) then
    return true
  end
  for _, figure in ipairs(state.laid.figures) do
    if figure.top >= block.first and figure.top <= block.last then
      return true
    end
  end
  return false
end

--- Lays the page out after `change`, and moves the cursor and the Visual
--- mode start by the rows the layout gained or lost above them. A position in
--- the rows that changed goes to the same share of the way down, or to the
--- row nearest that which has the first word of its row, as a table row and
--- its Markdown share their first cell.
local function relayout(state, change)
  local mode = vim.fn.mode()
  local anchor = vim.fn.getpos("v")
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  local before = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
  local top = vim.fn.line("w0", state.win)
  local old = state.looks
  change()
  M.draw(state)
  local first, last = changed_rows(old, state.looks)
  if not first then
    return
  end
  local delta = #state.looks - #old
  local left = state.left or 0
  local function map(lnum, col)
    local row = lnum - 1 - PREFIX
    if row < first then
      return lnum, col
    elseif row > last - delta then
      return lnum + delta, col
    end
    local lines = vim.api.nvim_buf_get_lines(state.buf, PREFIX + first, PREFIX + last + 1, false)
    local word = (before[lnum] or ""):match("[%w_]+")
    -- With no word to find, as on a table's border, the same share of the way
    -- down the rows.
    local old_rows = last - delta - first + 1
    local guess = math.min(math.floor((row - first) * #lines / math.max(old_rows, 1)) + 1, #lines)
    local n = guess
    if word then
      local best
      for i, line in ipairs(lines) do
        if line:find("%f[%w_]" .. word .. "%f[^%w_]") and (not best or math.abs(i - guess) < math.abs(best - guess)) then
          best = i
        end
      end
      n = best or guess
    end
    -- Past a revealed block's bar, on its first character of Markdown.
    local bar = (lines[n] or ""):match("^%s*┃ ?")
    return PREFIX + first + n, bar and #bar or left
  end
  local cl, cc = map(cursor[1], math.max(cursor[2], state.left or 0))
  state.relaying = true
  if mode == "v" or mode == "V" then
    local al, ac = map(anchor[2], anchor[3] - 1)
    vim.cmd.normal({ vim.keycode("<Esc>"), bang = true })
    vim.api.nvim_win_set_cursor(state.win, { al, ac })
    vim.cmd.normal({ mode, bang = true })
  end
  vim.api.nvim_win_set_cursor(state.win, { cl, cc })
  -- The view keeps its top row; only the rows below the block move. A drag
  -- keeps the cursor's row instead: the mouse stays on the same text, or a
  -- block that shrank would leave the mouse below it, drop out of the
  -- selection, grow back under the mouse, and so on.
  local tl = map(top, 0)
  if state.pressed then
    tl = math.max(cl - (cursor[1] - top), 1)
  end
  vim.api.nvim_win_call(state.win, function()
    vim.fn.winrestview({ topline = tl })
  end)
  M.clamp(state)
  if mode == "v" or mode == "V" then
    local selection = visual_selection(state)
    selection.visual = true
    set_selection(state, selection)
  end
  state.relaying = false
end

--- Shows the Markdown of exactly the blocks the Visual mode selection covers,
--- however far the cursor jumped: a block the selection leaves is drawn as
--- the reader shows it again. Out of Visual mode, every block is. One block
--- at a time, so each relayout moves the cursor and the selection's start by
--- one block.
function reveal_blocks(state)
  if state.relaying or not state.laid.blocks then
    return
  end
  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" then
    for _ = 1, 2 * #state.laid.blocks do
      local a = vim.fn.getpos("v")[2] - 1 - PREFIX
      local c = vim.api.nvim_win_get_cursor(state.win)[1] - 1 - PREFIX
      local from, to = math.min(a, c), math.max(a, c)
      local index, reveal
      for i, block in ipairs(state.laid.blocks) do
        local inside = block.last >= from and block.first <= to
        -- A drag only reveals, till release: a block that shrank where the
        -- view can't scroll leaves the mouse below it, and would grow back
        -- under the mouse at once.
        if state.revealed[i] and not inside and not state.pressed then
          index, reveal = i, nil
          break
        elseif inside and not state.revealed[i] and not index and revealable(state, block) then
          index, reveal = i, true
        end
      end
      if not index then
        return
      end
      relayout(state, function()
        state.revealed[index] = reveal
      end)
    end
  elseif mode == "n" and not state.pressed then
    -- While the button is down, a click in revealed Markdown starts a new
    -- selection on the Markdown it shows; release settles what stays.
    for i in pairs(state.revealed) do
      relayout(state, function()
        state.revealed[i] = nil
      end)
    end
  end
end

local function set_keys(state)
  local buf = state.buf
  local function map(lhs, fn, modes)
    vim.keymap.set(modes or "n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  -- Page keys stop at the end of the page in Visual mode as well.
  local page = { "n", "x" }
  local function by(rows, carry)
    return function()
      scroll(state, rows() * vim.v.count1, carry)
    end
  end
  -- Line keys move the reading cursor when there is one, else the page.
  local function line_by(rows)
    return function()
      if M.config.cursor then
        move_cursor(state, rows() * vim.v.count1)
      else
        scroll(state, rows() * vim.v.count1)
      end
    end
  end
  local one = function()
    return 1
  end
  local half = function()
    return math.floor(screen_step(state) / 2)
  end
  local screen = function()
    return screen_step(state)
  end
  local up = function()
    return -1
  end
  for _, lhs in ipairs({ "j", "<Down>", "<C-n>" }) do
    map(lhs, line_by(one))
  end
  for _, lhs in ipairs({ "k", "<Up>", "<C-p>" }) do
    map(lhs, line_by(up))
  end
  map("<C-e>", by(one), page)
  map("<C-y>", by(up), page)
  map("<C-d>", function()
    if M.config.cursor then
      half_page(state, 1)
    else
      by(half)()
    end
  end, page)
  map("<C-u>", function()
    if M.config.cursor then
      half_page(state, -1)
    else
      by(function()
        return -half()
      end)()
    end
  end, page)
  for _, lhs in ipairs({ "<C-f>", "<Space>", "<PageDown>" }) do
    -- In Visual mode <Space> is Neovim's: one cell right.
    map(lhs, by(screen, true), lhs == "<Space>" and "n" or page)
  end
  for _, lhs in ipairs({ "<C-b>", "<PageUp>" }) do
    map(lhs, by(function()
      return -screen()
    end, true), page)
  end
  map("gg", line_by(function()
    return -math.huge
  end))
  map("G", line_by(function()
    return math.huge
  end))
  -- The reading column, as leaf's `<`, `>` and `=`.
  map("<", function()
    set_width(state, math.max(math.max(state.column - WIDTH_STEP, 0), MIN_WIDTH))
  end)
  map(">", function()
    set_width(state, state.column + WIDTH_STEP)
  end)
  map("=", function()
    set_width(state, state.reading_width == "fit" and M.config.max_width or "fit")
  end)
  map("q", function()
    M.close(state)
  end)
  -- leaf's link history: H back, L forward.
  for _, lhs in ipairs({ "H", "<C-o>" }) do
    map(lhs, function()
      M.travel(state, "back")
    end)
  end
  map("L", function()
    M.travel(state, "forward")
  end)
  map("<Esc>", function()
    set_selection(state, nil)
  end)
  -- `y` copies the page text, as leaf's drag does, and keeps it marked.
  vim.keymap.set("x", "y", function()
    -- Copied before Visual mode ends: ending it lays revealed blocks out
    -- again, and the selection's offsets are in this layout. Keys typed fast
    -- come before CursorMoved, so the blocks the selection covers are
    -- revealed here first.
    reveal_blocks(state)
    set_selection(state, visual_selection(state))
    copy(state)
    -- Only the <Esc>: feedkeys with "x" would also run the keys typed after y.
    vim.cmd.normal({ vim.keycode("<Esc>"), bang = true })
    -- Neovim takes the marks away after y.
    set_selection(state, nil)
  end, { buffer = buf, silent = true })
  set_mouse(state)
end

function M.close(state)
  M.readers[state.buf] = nil
  clear_figures(state)
  if state.doc then
    core.doc_close(state.doc)
    state.doc = nil
  end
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
  sync_cursor()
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

--- Opens `path` in this window's reader, keeping where it came from in the
--- link history.
function M.go(state, path, direction)
  local history = state.history
  local here = vim.api.nvim_buf_get_name(state.source)
  if direction == "back" then
    history.back[#history.back + 1] = here
    history.forward = {}
  end
  local saved = state.saved
  M.close(state)
  vim.cmd.edit(vim.fn.fnameescape(path))
  M.open(saved, history)
end

function M.travel(state, direction)
  local history = state.history
  local from = direction == "back" and history.back or history.forward
  local into = direction == "back" and history.forward or history.back
  local path = table.remove(from)
  if not path then
    return
  end
  into[#into + 1] = vim.api.nvim_buf_get_name(state.source)
  local saved = state.saved
  M.close(state)
  vim.cmd.edit(vim.fn.fnameescape(path))
  M.open(saved, history)
end

--- Turns the current window into the reader for the current buffer.
--- `saved` gives the window options to restore on close, for a window split
--- from a reader, whose own options are the reader's.
function M.open(saved, history)
  local win = vim.api.nvim_get_current_win()
  local source = vim.api.nvim_get_current_buf()
  local state = {
    win = win,
    source = source,
    saved = {},
    history = history or { back = {}, forward = {} },
    uploads = {},
    stale = {},
    -- Top-level blocks Visual mode shows as Markdown.
    revealed = {},
    placed = {},
  }
  for _, name in ipairs(SAVED) do
    state.saved[name] = saved and saved[name] or vim.wo[win][name]
  end
  state.buf = vim.api.nvim_create_buf(false, true)
  local name = vim.api.nvim_buf_get_name(source)
  pcall(vim.api.nvim_buf_set_name, state.buf, "leaf://" .. (name ~= "" and name or tostring(source)))
  vim.bo[state.buf].bufhidden = "wipe"
  vim.bo[state.buf].filetype = "leaf"
  M.readers[state.buf] = state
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
  vim.api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, {
    group = state.group,
    callback = function()
      -- On WinLeave the reader is still the current window.
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(state.buf) then
          draw_cursor(state)
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = state.group,
    callback = function()
      M.clamp(state)
      draw_footer(state)
      redraw_figures(state)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWritePost", "TextChanged" }, {
    group = state.group,
    buffer = source,
    callback = function()
      M.draw(state, false, true)
    end,
  })
  vim.api.nvim_create_autocmd("TextChangedI", {
    group = state.group,
    buffer = source,
    callback = function()
      state.typed = (state.typed or 0) + 1
      local typed = state.typed
      vim.defer_fn(function()
        if state.typed == typed and M.readers[state.buf] then
          M.draw(state, false, true)
        end
      end, M.config.typing_pause)
    end,
  })
  vim.api.nvim_create_autocmd({ "ModeChanged", "CursorMoved" }, {
    group = state.group,
    buffer = state.buf,
    callback = function()
      local mode = vim.fn.mode()
      if mode == "n" and not state.pressed then
        to_text(state)
      end
      if mode == "v" or mode == "V" then
        -- A blank row has one cell, as an empty line has in Neovim; the
        -- column that j and k come back to stays.
        -- The cursor stays out of the margin, where a drag can put it.
        local view, left = vim.fn.winsaveview(), state.left or 0
        local blank = vim.api.nvim_get_current_line():find("^%s*$")
        if (blank and view.col ~= left) or view.col < left then
          vim.fn.winrestview({ col = left, curswant = blank and view.curswant or left })
        end
        local selection = visual_selection(state)
        selection.visual = true
        set_selection(state, selection)
      elseif state.visual and mode == "n" then
        set_selection(state, nil)
      end
      state.visual = mode == "v" or mode == "V"
      draw_cursor(state)
      reveal_blocks(state)
    end,
  })
  -- leaf drops its notice at the next key; mouse events don't count.
  vim.on_key(function(key, typed)
    -- A key the reader passes on to Neovim comes with no `typed`.
    local k = typed ~= "" and typed or key
    if state.notice and vim.api.nvim_get_current_buf() == state.buf and k:sub(1, 2) ~= "\128\253" then
      state.notice = nil
      vim.schedule(function()
        draw_footer(state)
      end)
    end
  end, ns)
  -- A window split from the reader (`:split`, `:vsplit`, `<C-w>s`) shows the
  -- same buffer; it gets a reader of its own instead, with its own width,
  -- scroll and footer.
  vim.api.nvim_create_autocmd("WinEnter", {
    group = state.group,
    callback = function()
      local other = vim.api.nvim_get_current_win()
      if other == state.win or vim.api.nvim_win_get_buf(other) ~= state.buf then
        return
      end
      vim.api.nvim_win_set_buf(other, state.source)
      M.open(state.saved)
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = state.group,
    buffer = state.buf,
    callback = function()
      M.readers[state.buf] = nil
      if state.footer_win and vim.api.nvim_win_is_valid(state.footer_win) then
        vim.api.nvim_win_close(state.footer_win, true)
      end
      clear_figures(state)
      pcall(vim.api.nvim_del_augroup_by_id, state.group)
      vim.on_key(nil, ns)
    end,
  })

  M.draw(state)
  if M.config.cursor then
    move_cursor(state, 0)
  end
  sync_cursor()
  theme.query(function()
    if vim.api.nvim_buf_is_valid(state.buf) then
      M.draw(state)
    end
  end)
  return state
end

return M
