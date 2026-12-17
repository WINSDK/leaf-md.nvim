-- Port of leaf src/render.rs: lays markdown out into rows of styled text
-- for a given column width.
--
-- Names and order follow render.rs, so a diff against upstream maps to a
-- diff here. Offsets into the page text are 0-based, as in Rust.

local core = require("leaf.core")
local font = require("leaf.font")
local S = require("leaf.style")
local util = require("leaf.util")

local M = {}

local REMOTE_IMAGE_ROWS = 12

M.DIM = "i8"
M.CODE = "i3"
local DIM, CODE = M.DIM, M.CODE

--- `MarkdownColors`: three heading colors and the link color, when colorful.
function M.uniform(heading)
  return { headings = { heading, heading, heading }, link = nil }
end

local IMAGE_MARK = "\239\191\188"
local IMAGE_SCHEME = "leaf-image:"

M.LinkUrls = { Show = "Show", Hide = "Hide", LabelsOnly = "LabelsOnly" }

local function link_eq(a, b)
  if a == nil or b == nil then
    return a == b
  end
  return a.kind == b.kind and a.dest == b.dest
end

-- Regexes of render.rs, as functions.

--- CENTERED: `(?s)^<div align="center">\n(.*?)\n</div>\s*$`, its capture.
local function centered_inner(html)
  local open = '<div align="center">\n'
  if not util.starts_with(html, open) then
    return nil
  end
  local from = #open + 1
  local search = #open
  while true do
    local i, j = html:find("\n</div>", search, true)
    if not i then
      return nil
    end
    if html:sub(j + 1):match("^%s*$") then
      return html:sub(from, i - 1)
    end
    search = i + 1
  end
end

--- HEADING: `^(#{1,6}) (.+)$` on one line.
local function heading_match(line)
  local hashes, rest = line:match("^(#+) (.+)$")
  if not hashes or #hashes > 6 or rest:find("\n", 1, true) then
    return nil
  end
  return #hashes, rest
end

--- HTML_TAG: `</?[A-Za-z][^>]*>`.
local function has_html_tag(s)
  return s:find("</?[A-Za-z][^>]*>") ~= nil
end

--- LINE_BREAK: `(?i)^<br\s*/?>$`.
local function is_line_break(html)
  return html:lower():match("^<br%s*/?>$") ~= nil
end

--- HTML_IMAGE: `(?i)^<img\b`.
local function is_html_image(html)
  local lower = html:lower()
  return util.starts_with(lower, "<img") and not lower:sub(5, 5):match("[%w_]")
end

function M.math_href(tex, display)
  return IMAGE_SCHEME .. "math:" .. (display and "display" or "inline") .. ":" .. util.trim(tex)
end

local KIND_STYLES = {
  a = S.DEFAULT, -- Plain
  b = S.add(S.fg(S.DEFAULT, DIM), S.ITALIC), -- Comment
  c = S.add(S.fg(S.DEFAULT, "i5"), S.BOLD), -- Keyword
  d = S.fg(S.DEFAULT, "i2"), -- String
  e = S.fg(S.DEFAULT, "i6"), -- Number
  f = S.fg(S.DEFAULT, "i4"), -- Function
  g = S.fg(S.DEFAULT, "i6"), -- Type
  h = S.fg(S.DEFAULT, "i3"), -- Constant
  i = S.fg(S.DEFAULT, "i5"), -- Tag
  j = S.fg(S.DEFAULT, "i6"), -- Attribute
  k = S.fg(S.DEFAULT, DIM), -- Punct
  l = S.fg(S.DEFAULT, "i2"), -- Added
  m = S.fg(S.DEFAULT, "i1"), -- Removed
  n = S.add(S.fg(S.DEFAULT, "i6"), S.ITALIC), -- Special
}

---------------------------------------------------------------------------
-- Markdown into a small tree.

local Builder = {}
Builder.__index = Builder

local function frame_blocks(frame)
  if frame.kind == "Item" then
    return frame.item.blocks
  elseif frame.kind == "List" then
    if #frame.items == 0 then
      frame.items[1] = { blocks = {} }
    end
    return frame.items[#frame.items].blocks
  end
  return frame.blocks
end

function Builder:style()
  return self.styles[#self.styles] or S.DEFAULT
end

function Builder:push_style(f)
  self.styles[#self.styles + 1] = f(self:style())
end

function Builder:pop_style()
  self.styles[#self.styles] = nil
end

function Builder:text(text)
  self.inline_start = self.inline_start or self.event_start
  local style = self:style()
  local link = self.links[#self.links]
  local run = self.inlines[#self.inlines]
  if run and S.eq(run.style, style) and link_eq(run.link, link) and run.link_suffix == "None" and run.math == nil then
    run.text = run.text .. text
  else
    self.inlines[#self.inlines + 1] = { text = text, style = style, link = link, link_suffix = "None" }
  end
end

function Builder:math(source, tex, display)
  local run = {
    text = source,
    style = S.fg(self:style(), CODE),
    link = self.links[#self.links],
    link_suffix = "None",
    math = M.math_href(tex, display),
  }
  if display and self.table == nil and not self.in_heading and #self.links == 0 then
    self:flush_paragraph()
    self:emit({ kind = "DisplayMath", run = run })
  else
    self.inline_start = self.inline_start or self.event_start
    self.inlines[#self.inlines + 1] = run
  end
end

function Builder:emit(node)
  self:emit_at(node, self.event_start)
end

function Builder:emit_at(node, start)
  if #self.stack == 1 then
    self.root_offsets[#self.root_offsets + 1] = start
  end
  local frame = self.stack[#self.stack]
  if frame then
    local blocks = frame_blocks(frame)
    blocks[#blocks + 1] = node
  end
end

function Builder:image(href, link)
  self.images[#self.images + 1] = { href = href, link = link or self.links[#self.links] }
  self:text(IMAGE_MARK)
end

local function only_marks_or_space(text)
  for _, ch in ipairs(util.chars(text)) do
    if ch ~= IMAGE_MARK and not util.is_whitespace(ch) then
      return false
    end
  end
  return true
end

--- Ends the inline text gathered so far as a paragraph (or figures).
function Builder:flush_paragraph()
  local start = self.inline_start or self.event_start
  self.inline_start = nil
  local inlines, images = self.inlines, self.images
  self.inlines, self.images = {}, {}
  local only_images = #images > 0
  if only_images then
    for _, run in ipairs(inlines) do
      if not (run.link_suffix == "AfterImage" or only_marks_or_space(run.text)) then
        only_images = false
        break
      end
    end
  end
  if only_images then
    self:emit_at({ kind = "Figures", images = images }, start)
    return
  end
  for _, run in ipairs(inlines) do
    if util.trim(run.text) ~= "" then
      if #images > 0 then
        for _, r in ipairs(inlines) do
          r.text = util.replace(r.text, IMAGE_MARK, "")
        end
      end
      self:emit_at({ kind = "Paragraph", runs = inlines }, start)
      return
    end
  end
end

--- The fence's language, when it names one.
local function fence_lang(info)
  for part in info:gmatch("[^%s,]+") do
    if not util.starts_with(part, "line=") then
      return part
    end
  end
  return nil
end

--- The first line number a fence asks for with `line=N`.
local function fence_first_line(info)
  for part in info:gmatch("%S+") do
    if util.starts_with(part, "line=") then
      local n = part:sub(6)
      if n:match("^%+?%d+$") then
        return tonumber(n)
      end
      return nil
    end
  end
  return nil
end

function M.code_style(kind)
  return KIND_STYLES[kind] or S.DEFAULT
end

local parse_with_offsets

local function parse(markdown, read_html, link_urls)
  local nodes = {}
  for _, pair in ipairs(parse_with_offsets(markdown, read_html, link_urls)) do
    nodes[#nodes + 1] = pair[1]
  end
  return nodes
end

parse_with_offsets = function(markdown, read_html, link_urls)
  local b = setmetatable({
    stack = { { kind = "Root", blocks = {} } },
    styles = {},
    inlines = {},
    images = {},
    links = {},
    code = nil,
    html = nil,
    table = nil,
    read_html = read_html,
    in_heading = false,
    event_start = 0,
    inline_start = nil,
    root_offsets = {},
  }, Builder)
  local image_depth = 0
  local image_kinds = {}
  local events = core.events(markdown, true)
  local i = 0
  while i < #events do
    i = i + 1
    local ev = events[i]
    local kind, span_start = ev[1], ev[2]
    b.event_start = span_start
    if kind == "S" then
      local tag = ev[4]
      local name = tag[1]
      if name == "Paragraph" then
        b:flush_paragraph()
        b.inline_start = span_start
      elseif name == "Heading" then
        b:flush_paragraph()
        b.in_heading = true
      elseif name == "BlockQuote" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "Quote", quote = tag[2], blocks = {} }
      elseif name == "FootnoteDefinition" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "Footnote", label = tag[2], blocks = {} }
      elseif name == "DefinitionList" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "Definitions", blocks = {} }
      elseif name == "DefinitionListTitle" then
        b:flush_paragraph()
      elseif name == "DefinitionListDefinition" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "Definition", blocks = {} }
      elseif name == "CodeBlock" then
        b:flush_paragraph()
        local info = tag[2]
        if info then
          b.code = { lang = fence_lang(info), first_line = fence_first_line(info), text = {} }
        else
          b.code = { text = {} }
        end
      elseif name == "HtmlBlock" then
        b:flush_paragraph()
        b.html = {}
      elseif name == "List" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "List", start = tag[2], items = {}, tight = true }
      elseif name == "Item" then
        b:flush_paragraph()
        b.stack[#b.stack + 1] = { kind = "Item", item = { start = read_html and span_start or nil, blocks = {} } }
      elseif name == "Table" then
        b:flush_paragraph()
        b.table = { head = {}, rows = {}, row = {} }
      elseif name == "TableCell" then
        b.inlines = {}
        b.inline_start = nil
      elseif name == "Emphasis" then
        b:push_style(function(s)
          return S.add(s, S.ITALIC)
        end)
      elseif name == "Strong" then
        b:push_style(function(s)
          return S.add(s, S.BOLD)
        end)
      elseif name == "Strikethrough" then
        b:push_style(function(s)
          return S.add(s, S.DIM + S.CROSSED_OUT)
        end)
      elseif name == "Link" then
        b.links[#b.links + 1] = { kind = tag[3] and "Note" or "Url", dest = tag[2] }
        b:push_style(function(s)
          return S.add(s, S.UNDERLINED)
        end)
      elseif name == "Image" then
        image_kinds[#image_kinds + 1] = tag[3]
        if tag[3] then
          b.links[#b.links + 1] = { kind = "Note", dest = tag[2] }
          b:push_style(function(s)
            return S.add(s, S.UNDERLINED)
          end)
        else
          image_depth = image_depth + 1
          b:image(tag[2], nil)
        end
      end
    elseif kind == "E" then
      local tag = ev[4]
      local name = tag[1]
      if name == "Paragraph" then
        -- In a loose list, items hold paragraphs.
        local top, below = b.stack[#b.stack], b.stack[#b.stack - 1]
        if top and top.kind == "Item" and below and below.kind == "List" then
          below.tight = false
        end
        b:flush_paragraph()
      elseif name == "Heading" then
        b.in_heading = false
        local inlines = b.inlines
        b.inlines = {}
        b.inline_start = nil
        b.images = {}
        b:emit({ kind = "Heading", depth = tag[2], runs = inlines })
      elseif name == "BlockQuote" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame.kind == "Quote" then
          b:emit({ kind = "Quote", quote = frame.quote, blocks = frame.blocks })
        end
      elseif name == "FootnoteDefinition" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame.kind == "Footnote" then
          b:emit({ kind = "Footnote", label = frame.label, blocks = frame.blocks })
        end
      elseif name == "DefinitionList" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame.kind == "Definitions" then
          b:emit({ kind = "Definitions", blocks = frame.blocks })
        end
      elseif name == "DefinitionListTitle" then
        for _, run in ipairs(b.inlines) do
          run.style = S.add(run.style, S.BOLD)
        end
        b:flush_paragraph()
      elseif name == "DefinitionListDefinition" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame.kind == "Definition" then
          b:emit({ kind = "Definition", blocks = frame.blocks })
        end
      elseif name == "CodeBlock" then
        local code = b.code
        b.code = nil
        if code then
          local text = table.concat(code.text)
          if text:sub(-1) == "\n" then
            text = text:sub(1, -2)
          end
          if text:find("\t", 1, true) then
            text = util.replace(text, "\t", "    ")
          end
          b:emit({ kind = "Code", lang = code.lang, text = text, first_line = code.first_line })
        end
      elseif name == "HtmlBlock" then
        local html = b.html
        b.html = nil
        if html then
          html = table.concat(html)
          local inner = centered_inner(html)
          if inner and not has_html_tag(inner) then
            b:emit({ kind = "Centered", content = inner })
          elseif b.read_html then
            -- Other HTML (a README's centered logo, <details>) is read as the markdown it stands for.
            local md = core.htmd(html)
            if md then
              for _, node in ipairs(parse(md, false, link_urls)) do
                b:emit(node)
              end
            end
          end
        end
      elseif name == "List" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame.kind == "List" then
          b:emit({ kind = "List", start = frame.start, items = frame.items, tight = frame.tight })
        end
      elseif name == "Item" then
        b:flush_paragraph()
        local frame = table.remove(b.stack)
        if frame and frame.kind == "Item" then
          local list = b.stack[#b.stack]
          if list and list.kind == "List" then
            list.items[#list.items + 1] = frame.item
          end
        end
      elseif name == "TableCell" then
        local cell = b.inlines
        b.inlines = {}
        b.inline_start = nil
        if b.table then
          b.table.row[#b.table.row + 1] = cell
        end
      elseif name == "TableHead" then
        if b.table then
          b.table.head = b.table.row
          b.table.row = {}
        end
      elseif name == "TableRow" then
        if b.table then
          b.table.rows[#b.table.rows + 1] = b.table.row
          b.table.row = {}
        end
      elseif name == "Table" then
        local t = b.table
        b.table = nil
        if t then
          b:emit({ kind = "Table", head = t.head, rows = t.rows })
        end
      elseif name == "Emphasis" or name == "Strong" or name == "Strikethrough" then
        b:pop_style()
      elseif name == "Link" then
        b:pop_style()
        -- The URL shown after the label is part of the link, so it's clickable too.
        local last = b.inlines[#b.inlines]
        local label = last and last.text or ""
        local link = b.links[#b.links]
        if link and link.kind == "Url" and not util.starts_with(link.dest, "#") and not util.ends_with(label, link.dest) then
          local url = link.dest
          local suffix = "None"
          for r = #b.inlines, 1, -1 do
            local run = b.inlines[r]
            if not (link_eq(run.link, link) and run.link_suffix == "None") then
              break
            end
            if not only_marks_or_space(run.text) then
              suffix = "AfterText"
              break
            end
            if run.text:find(IMAGE_MARK, 1, true) then
              suffix = "AfterImage"
            end
          end
          if link_urls ~= M.LinkUrls.LabelsOnly or suffix ~= "AfterText" then
            b.inlines[#b.inlines + 1] = {
              text = " (" .. url .. ")",
              style = S.remove(S.fg(b:style(), DIM), S.UNDERLINED),
              link = { kind = "Url", dest = url },
              link_suffix = suffix,
            }
          end
        end
        b.links[#b.links] = nil
      elseif name == "Image" then
        local wiki = table.remove(image_kinds)
        if wiki then
          b:pop_style()
          b.links[#b.links] = nil
        else
          image_depth = math.max(0, image_depth - 1)
        end
      end
    elseif kind == "Text" then
      if b.code then
        b.code.text[#b.code.text + 1] = ev[4]
      elseif image_depth == 0 then
        b:text(ev[4])
      end
    elseif kind == "Code" then
      b:push_style(function(s)
        return S.fg(s, CODE)
      end)
      b:text(ev[4])
      b:pop_style()
    elseif kind == "Html" then
      if b.html then
        b.html[#b.html + 1] = ev[4]
      end
    elseif kind == "InlineHtml" then
      local html = ev[4]
      if is_line_break(html) then
        b:text("\n")
      elseif b.read_html and image_depth == 0 then
        -- CommonMark emits each tag in <a><img></a> separately.
        -- Convert them together so the image keeps its link.
        local parts = { html }
        local has_image = is_html_image(html)
        while events[i + 1] and events[i + 1][1] == "InlineHtml" and not is_line_break(events[i + 1][4]) do
          i = i + 1
          has_image = has_image or is_html_image(events[i][4])
          parts[#parts + 1] = events[i][4]
        end
        local md = has_image and core.htmd(table.concat(parts))
        if md then
          for _, node in ipairs(parse(md, false, link_urls)) do
            if node.kind == "Figures" then
              for _, image in ipairs(node.images) do
                b:image(image.href, image.link)
              end
            end
          end
        end
      end
    elseif kind == "FootnoteReference" then
      b:push_style(function(s)
        return S.fg(s, DIM)
      end)
      b:text("[" .. ev[4] .. "]")
      b:pop_style()
    elseif kind == "InlineMath" then
      if image_depth == 0 then
        -- GitHub also accepts $`...`$ for inline math.
        local tex = ev[4]
        local inner = tex
        if #tex >= 2 and tex:sub(1, 1) == "`" and tex:sub(-1) == "`" then
          inner = tex:sub(2, -2)
        end
        b:math("$" .. tex .. "$", inner, false)
      end
    elseif kind == "DisplayMath" then
      if image_depth == 0 then
        b:math("$$" .. ev[4] .. "$$", ev[4], true)
      end
    elseif kind == "SoftBreak" then
      b:text(" ")
    elseif kind == "HardBreak" then
      b:text("\n")
    elseif kind == "Rule" then
      b:flush_paragraph()
      b:emit({ kind = "Rule" })
    elseif kind == "TaskListMarker" then
      b:text(ev[4] and "[x] " or "[ ] ")
    end
  end
  b:flush_paragraph()
  local out = {}
  for n, node in ipairs(b.stack[1].blocks) do
    if b.root_offsets[n] == nil then
      break
    end
    out[#out + 1] = { node, b.root_offsets[n] }
  end
  return out
end

---------------------------------------------------------------------------
-- Layout.

local function char_width(c)
  local byte = c:byte()
  if #c == 1 and byte >= 32 and byte <= 126 then
    return 1
  elseif c == "\n" then
    return 0
  end
  local w = core.width(util.codepoint(c))
  return w < 0 and 0 or w
end
M.char_width = char_width

-- Cells are { c, style, offset } for text, or { math = {...} } for an equation.
local function cell_cols(cell, width)
  if cell.math then
    return math.min(cell.math.cols, width)
  end
  return char_width(cell.c)
end

local function cell_is(cell, ch)
  return cell.c == ch
end

local function char_cols(c)
  return char_width(c)
end

local function char_is(c, ch)
  return c == ch
end

local function math_rows(m, width)
  return math.ceil(m.rows * math.min(m.cols, width) / m.cols)
end

--- `cells_width` over items[from..to) (0-based, half-open).
local function width_of(items, from, to, width, cols)
  local total = 0
  for k = from + 1, to do
    total = math.min(total + cols(items[k], width), 65535)
  end
  return total
end

local function line_height(cells, from, to, width)
  local h = nil
  for k = from + 1, to do
    local m = cells[k].math
    if m then
      local r = math_rows(m, width)
      h = h and math.max(h, r) or r
    end
  end
  return h or 1
end

--- Breaks items into lines at most `width` wide: at spaces for "Word"
--- (breaking a word only when it alone is too wide), anywhere for "Char".
--- Newlines always break. Spaces at a break are dropped. Returns 0-based,
--- half-open ranges.
local function wrap_ranges(items, width, wrap, cols, is)
  width = math.max(width, 1)
  local lines = {}
  local n = #items
  local hs = 0
  while true do
    local he = hs
    while he < n and not is(items[he + 1], "\n") do
      he = he + 1
    end
    local base = hs
    local len = he - hs
    local function at(k)
      return items[base + k + 1]
    end
    local start, stop, used = 0, 0, 0
    if wrap == "Char" then
      for k = 0, len - 1 do
        local w = cols(at(k), width)
        if w > math.max(width - used, 0) and stop > start then
          lines[#lines + 1] = { base + start, base + stop }
          start = k
          used = 0
        end
        stop = k + 1
        used = used + w
      end
    else
      local k = 0
      while k < len do
        local space_start = k
        while k < len and is(at(k), " ") do
          k = k + 1
        end
        local word_start = k
        while k < len and not is(at(k), " ") do
          k = k + 1
        end
        local space_w = width_of(items, base + space_start, base + word_start, width, cols)
        local word_w = width_of(items, base + word_start, base + k, width, cols)
        if stop > start and used + space_w + word_w > width then
          lines[#lines + 1] = { base + start, base + stop }
          start = word_start
          stop = word_start
          used = 0
        elseif stop > start then
          stop = word_start
          used = math.min(used + space_w, 65535)
        else
          -- Spaces opening a line are dropped.
          start = word_start
          stop = word_start
        end
        if word_w > width then
          for j = word_start, k - 1 do
            local w = cols(at(j), width)
            if w > math.max(width - used, 0) and stop > start then
              lines[#lines + 1] = { base + start, base + stop }
              start = j
              used = 0
            end
            stop = j + 1
            used = used + w
          end
        else
          stop = k
          used = used + word_w
        end
      end
    end
    lines[#lines + 1] = { base + start, base + stop }
    if he >= n then
      break
    end
    hs = he + 1
  end
  return lines
end

--- Groups cells[from..to) into same-styled segments starting at column `x`.
local function segs(cells, from, to, x)
  local out = {}
  local col = x
  local k = from + 1
  while k <= to do
    local style, offset = cells[k].style, cells[k].offset
    local j = k + 1
    while j <= to do
      local c, prev = cells[j], cells[j - 1].offset
      local continues
      if prev then
        continues = S.eq(c.style, style) and c.offset == prev + 1
      else
        continues = S.eq(c.style, style) and c.offset == nil
      end
      if not continues then
        break
      end
      j = j + 1
    end
    local text = {}
    local seg_x = col
    for m = k, j - 1 do
      text[#text + 1] = cells[m].c
      col = col + char_width(cells[m].c)
    end
    out[#out + 1] = { x = seg_x, text = table.concat(text), style = style, offset = offset }
    k = j
  end
  return out
end

local Ctx = {}
Ctx.__index = Ctx

function Ctx:blank()
  self.laid.rows[#self.laid.rows + 1] = { segs = {} }
end

--- Adds readable text to the page text; returns where it starts.
function Ctx:record(text)
  local t = self.laid.text
  local start = #t
  for _, ch in ipairs(util.chars(text)) do
    t[#t + 1] = ch
  end
  t[#t + 1] = "\n"
  return start
end

--- Characters of inline runs, recorded in the page text.
function Ctx:cells(runs)
  local t = self.laid.text
  local cells = {}
  for _, run in ipairs(runs) do
    local start = #t
    local style = run.style
    if self.colors.link and run.link and S.has(style, S.UNDERLINED) then
      style = S.fg(style, self.colors.link)
    end
    local chars = util.chars(run.text)
    for _, ch in ipairs(chars) do
      t[#t + 1] = ch
    end
    local stop = #t
    local size = run.math and self.image_sizes(run.math)
    if size then
      local cols, rows = self:math_cells(65535, size)
      cells[#cells + 1] = { math = { href = run.math, link = run.link, offset = start, cols = cols, rows = rows } }
    elseif self.link_urls == M.LinkUrls.Show or run.link_suffix ~= "AfterText" then
      for n, ch in ipairs(chars) do
        cells[#cells + 1] = { c = ch, style = style, offset = start + n - 1 }
      end
    else
      self.laid.hidden_link_urls[#self.laid.hidden_link_urls + 1] = { start, stop }
    end
    if run.link and start < stop then
      -- A link split across styles (`[**a** b](x)`) is one span.
      local last = self.laid.links[#self.laid.links]
      if last and last[2] == start and link_eq(last[3], run.link) then
        last[2] = stop
      else
        self.laid.links[#self.laid.links + 1] = { start, stop, run.link }
      end
    end
  end
  t[#t + 1] = "\n"
  return cells
end

local PIXELS_PER_COLUMN = 8

function Ctx:math_cells(width, size)
  local w, h = size.pixels[1], size.pixels[2]
  local natural = math.min(math.max(math.ceil(w / PIXELS_PER_COLUMN), 1), 65535)
  local cols = math.min(natural, math.max(width, 1))
  local height = h * cols / natural
  local row_height = PIXELS_PER_COLUMN * math.max(self.cell[2], 1) / math.max(self.cell[1], 1)
  local rows = math.min(math.max(math.ceil(height / row_height), 1), math.max(self.max_image_rows, 1))
  return cols, rows
end

--- Lays out `runs` in rows `width` wide from column `x`.
function Ctx:flow_runs(runs, x, width, align, wrap)
  local run = runs[1]
  if #runs == 1 and run.math == nil and run.link == nil and run.link_suffix == "None" then
    local start = self:record(run.text)
    local t = self.laid.text
    local text = {}
    for k = start + 1, #t - 1 do
      text[#text + 1] = t[k]
    end
    for _, range in ipairs(wrap_ranges(text, width, wrap, char_cols, char_is)) do
      local lx = x
      if align == "Center" then
        lx = x + math.floor(math.max(width - width_of(text, range[1], range[2], width, char_cols), 0) / 2)
      end
      if range[1] == range[2] then
        self.laid.rows[#self.laid.rows + 1] = { segs = {} }
      else
        self.laid.rows[#self.laid.rows + 1] = {
          segs = {
            {
              x = lx,
              text = table.concat(text, "", range[1] + 1, range[2]),
              style = run.style,
              offset = start + range[1],
            },
          },
        }
      end
    end
    return
  end
  self:flow(self:cells(runs), x, width, align, wrap)
end

--- Lays out cells in rows `width` wide from column `x`.
function Ctx:flow(cells, x, width, align, wrap)
  for _, range in ipairs(wrap_ranges(cells, width, wrap, cell_cols, cell_is)) do
    local lx = x
    if align == "Center" then
      lx = x + math.floor(math.max(width - width_of(cells, range[1], range[2], width, cell_cols), 0) / 2)
    end
    local height = line_height(cells, range[1], range[2], width)
    local line_segs = self:line(cells, range[1], range[2], lx, width, height)
    for _ = 1, height do
      self.laid.rows[#self.laid.rows + 1] = { segs = {} }
    end
    local row = #self.laid.rows - math.ceil(height / 2)
    self.laid.rows[row + 1] = { segs = line_segs }
  end
end

--- Places math beside the line's text, centered within its row budget.
function Ctx:line(cells, from, to, x, width, height)
  local col = x
  local start = from
  local output = {}
  for k = from, to - 1 do
    local m = cells[k + 1].math
    if m then
      for _, seg in ipairs(segs(cells, start, k, col)) do
        output[#output + 1] = seg
      end
      col = col + width_of(cells, start, k, width, cell_cols)
      local cols = math.min(m.cols, width)
      local rows = math_rows(m, width)
      self.laid.figures[#self.laid.figures + 1] = {
        href = m.href,
        link = m.link,
        top = #self.laid.rows + math.floor((height - rows) / 2),
        x = col,
        cols = cols,
        rows = rows,
      }
      output[#output + 1] = { x = col, text = " ", style = S.DEFAULT, offset = m.offset }
      col = col + cols
      start = k + 1
    end
  end
  for _, seg in ipairs(segs(cells, start, to, col)) do
    output[#output + 1] = seg
  end
  return output
end

function Ctx:display_math(href, source, x, width)
  local size = self.image_sizes(href)
  if not size then
    return false
  end
  local cols, rows = self:math_cells(width, size)
  self:record(source)
  self.laid.figures[#self.laid.figures + 1] = {
    href = href,
    top = #self.laid.rows,
    x = x + math.floor(math.max(width - cols, 0) / 2),
    cols = cols,
    rows = rows,
  }
  for _ = 1, rows do
    self:blank()
  end
  return true
end

function Ctx:heading(depth, runs, x, width, align)
  local parts = {}
  for _, r in ipairs(runs) do
    parts[#parts + 1] = r.text
  end
  local text = table.concat(parts)
  local accent = S.fg(S.DEFAULT, self.colors.headings[math.min(depth, 3)])
  self.laid.headings[#self.laid.headings + 1] = {
    index = #self.laid.headings,
    level = depth,
    title = util.trim(util.replace(text, IMAGE_MARK, "")),
    row = #self.laid.rows,
  }
  -- The terminal has one font size, so rank comes from size where it fits
  -- (large letters for a short title), then weight and space.
  local was_big = depth == 1 and font.width(text) <= width
  if was_big then
    for _, r in ipairs(runs) do
      if r.math or S.has(r.style, S.UNDERLINED) then
        was_big = false
        break
      end
    end
  end
  local style
  if depth <= 3 then
    style = S.add(accent, S.BOLD)
  else
    style = S.add(accent, S.BOLD + S.ITALIC)
  end
  if was_big and font.covers(text) then
    local w = font.width(text)
    local hx = align == "Center" and x + math.floor((width - w) / 2) or x
    for _, row in ipairs(font.render(text)) do
      self.laid.rows[#self.laid.rows + 1] = { segs = { { x = hx, text = row, style = accent } } }
    end
  elseif was_big then
    -- Draw the title in regular letters, left out of the selectable text.
    local cells = {}
    for _, run in ipairs(runs) do
      local st = S.patch(style, run.style)
      for _, ch in ipairs(util.chars(run.text)) do
        if ch ~= IMAGE_MARK then
          cells[#cells + 1] = { c = ch, style = st }
        end
      end
    end
    self:flow(cells, x, width, align, "Word")
  else
    local patched = {}
    for _, r in ipairs(runs) do
      patched[#patched + 1] = {
        text = util.replace(r.text, IMAGE_MARK, " "),
        style = S.patch(style, r.style),
        link = r.link,
        link_suffix = r.link_suffix,
        math = r.math,
      }
    end
    self:flow_runs(patched, x, width, align, "Word")
  end
end

--- Terminal cell size for an image (render.rs `image_cells`).
function M.image_cells(max_cols, size, cell, max_image_rows)
  local w, h = math.max(size.pixels[1], 1), math.max(size.pixels[2], 1)
  local cw, ch = math.max(cell[1], 1), math.max(cell[2], 1)
  max_cols = math.max(max_cols, 1)
  local max_rows = math.max(max_image_rows, 1)
  local cols = math.min(math.max(math.ceil(w / PIXELS_PER_COLUMN), 1), max_cols)
  local rows = cols * cw * h / w / ch
  rows = math.min(math.max(math.floor(rows + 0.5), 1), max_rows)
  return cols, rows
end

function Ctx:figures(images, x, width)
  local line = {}
  local used = 0
  for _, image in ipairs(images) do
    local cols, rows
    local size = self.image_sizes(image.href)
    if size then
      cols, rows = M.image_cells(width, size, self.cell, self.max_image_rows)
    elseif util.starts_with(image.href, "http") then
      cols, rows = width, REMOTE_IMAGE_ROWS
    end
    if cols then
      local gap = #line > 0 and 1 or 0
      if used + gap + cols > width or image.link == nil then
        self:figure_line(line, x, width, used)
        line = {}
        used = 0
      end
      local left = used + (#line > 0 and 1 or 0)
      line[#line + 1] = { href = image.href, link = image.link, top = #self.laid.rows, x = left, cols = cols, rows = rows }
      used = left + cols
      if image.link == nil or cols > width then
        self:figure_line(line, x, width, used)
        line = {}
        used = 0
      end
    end
  end
  self:figure_line(line, x, width, used)
end

function Ctx:figure_line(line, x, width, used)
  local left = x + math.floor(math.max(width - used, 0) / 2)
  local rows = 0
  for _, figure in ipairs(line) do
    figure.x = figure.x + left
    rows = math.max(rows, figure.rows)
    self.laid.figures[#self.laid.figures + 1] = figure
  end
  for _ = 1, rows do
    self:blank()
  end
end

--- A centered block: each line a heading or a line of text.
function Ctx:centered(content, x, width)
  for _, line in ipairs(util.lines(content)) do
    local depth, title = heading_match(line)
    if depth then
      self:blank()
      self:heading(depth, { { text = title, style = S.DEFAULT, link_suffix = "None" } }, x, width, "Center")
      self:blank()
    else
      local text, style
      if #line >= 2 and line:sub(1, 1) == "*" and line:sub(-1) == "*" then
        text, style = util.replace(line:sub(2, -2), "\\*", "*"), S.add(S.DEFAULT, S.ITALIC)
      else
        text, style = util.replace(line, "\\*", "*"), S.DEFAULT
      end
      if util.starts_with(text, "- ") then
        text = "• " .. text:sub(3)
      end
      self:flow_runs({ { text = text, style = style, link_suffix = "None" } }, x, width, "Center", "Word")
    end
  end
end

--- Whole files get line numbers, fenced blocks a rule.
function Ctx:code(code, lang, first, x, width)
  local numbers
  if first then
    local _, newlines = code:gsub("\n", "")
    local digits = #tostring(first + newlines)
    if digits + 3 < width then
      numbers = { first = first, digits = digits }
    end
  end
  local gutter = numbers and numbers.digits + 3 or 2
  local room = math.max(width - gutter, 1)
  local start = self:record(code)
  local t = self.laid.text
  local kinds = core.syntax(code, lang)
  local function style_at(i)
    return M.code_style(kinds:sub(i + 1, i + 1))
  end
  local offset = 0
  local n = 0
  local pos = start + 1
  local stop = #t - 1
  while true do
    local line = {}
    while pos <= stop and t[pos] ~= "\n" do
      line[#line + 1] = t[pos]
      pos = pos + 1
    end
    for row, range in ipairs(wrap_ranges(line, room, "Char", char_cols, char_is)) do
      local label
      if numbers and row == 1 then
        label = string.format("%" .. numbers.digits .. "d", numbers.first + n)
      elseif not numbers then
        label = "┃"
      end
      local row_segs = {}
      if label then
        row_segs[#row_segs + 1] = { x = x, text = label, style = S.fg(S.DEFAULT, DIM) }
      end
      local col = x + gutter
      local k = range[1]
      while k < range[2] do
        local current = style_at(offset)
        local len = range[2] - k
        if kinds ~= "" then
          for m = 1, range[2] - k - 1 do
            if not S.eq(style_at(offset + m), current) then
              len = m
              break
            end
          end
        end
        row_segs[#row_segs + 1] = {
          x = col,
          text = table.concat(line, "", k + 1, k + len),
          style = current,
          offset = start + offset,
        }
        col = col + width_of(line, k, k + len, room, char_cols)
        offset = offset + len
        k = k + len
      end
      self.laid.rows[#self.laid.rows + 1] = { segs = row_segs }
    end
    offset = offset + 1
    n = n + 1
    if pos > stop then
      break
    end
    pos = pos + 1
  end
end

function Ctx:list(start, items, tight, x, width)
  local markers = {}
  local marker_width = 0
  for i = 1, #items do
    markers[i] = start and (string.format("%d", start + i - 1) .. ".") or "-"
    marker_width = math.max(marker_width, #util.chars(markers[i]))
  end
  if #items == 0 then
    marker_width = 1
  end
  for i, item in ipairs(items) do
    if i > 1 and not tight then
      self:blank()
    end
    self:hanging(markers[i], marker_width, item.blocks, x, width, not tight)
  end
end

--- Blocks hung beside a dim marker `marker_width` wide, as a list item or footnote.
function Ctx:hanging(marker, marker_width, blocks, x, width, spaced)
  local first = #self.laid.rows
  self:children(blocks, x + marker_width + 1, math.max(width - (marker_width + 1), 1), spaced)
  if #self.laid.rows == first then
    self:blank()
  end
  table.insert(self.laid.rows[first + 1].segs, 1, { x = x, text = marker, style = S.fg(S.DEFAULT, DIM) })
end

--- A quote is muted and italic beside a dim bar. An alert keeps its text
--- plain under its kind, beside a bar in the text color.
function Ctx:quote(kind, blocks, x, width)
  local first = #self.laid.rows
  if kind then
    self.laid.rows[#self.laid.rows + 1] = { segs = { { x = x + 2, text = kind, style = S.add(S.DEFAULT, S.BOLD) } } }
  end
  local body = #self.laid.rows
  if not kind then
    self.quote_depth = self.quote_depth + 1
  end
  self:children(blocks, x + 2, math.max(width - 2, 1), true)
  if not kind then
    self.quote_depth = self.quote_depth - 1
    for r = body + 1, #self.laid.rows do
      for _, seg in ipairs(self.laid.rows[r].segs) do
        -- Colored link labels stay colored; everything else is muted.
        if self.colors.link == nil or seg.style.fg ~= self.colors.link then
          seg.style = S.fg(seg.style, DIM)
        end
        seg.style = S.add(seg.style, S.ITALIC)
      end
    end
  end
  local bar = kind and S.DEFAULT or S.fg(S.DEFAULT, DIM)
  for r = first + 1, #self.laid.rows do
    table.insert(self.laid.rows[r].segs, 1, { x = x, text = "│", style = bar })
  end
end

local function stable_sort_by_x(list)
  for i = 2, #list do
    local v = list[i]
    local j = i - 1
    while j >= 1 and list[j].x > v.x do
      list[j + 1] = list[j]
      j = j - 1
    end
    list[j + 1] = v
  end
end

function Ctx:table(head, body, x, width)
  local columns = #head
  for _, row in ipairs(body) do
    columns = math.max(columns, #row)
  end
  if columns == 0 then
    return
  end
  local bold = S.add(S.DEFAULT, S.BOLD)
  local bold_head = {}
  for c, runs in ipairs(head) do
    bold_head[c] = {}
    for _, run in ipairs(runs) do
      bold_head[c][#bold_head[c] + 1] = {
        text = run.text,
        style = S.patch(run.style, bold),
        link = run.link,
        link_suffix = run.link_suffix,
        math = run.math,
      }
    end
  end
  local all = { bold_head }
  for _, row in ipairs(body) do
    all[#all + 1] = row
  end
  -- Cell characters, recorded in the page text row by row.
  local cells = {}
  for r, row in ipairs(all) do
    cells[r] = {}
    for c = 1, columns do
      cells[r][c] = self:cells(row[c] or {})
    end
  end
  local function line_width(cs)
    local best, cur = 0, 0
    for _, cell in ipairs(cs) do
      if cell.c == "\n" then
        best = math.max(best, cur)
        cur = 0
      else
        cur = math.min(cur + cell_cols(cell, 65535), 65535)
      end
    end
    return math.max(best, cur)
  end
  local widths = {}
  for c = 1, columns do
    local w = 0
    for r = 1, #cells do
      w = math.max(w, line_width(cells[r][c]))
    end
    widths[c] = math.max(w, 1)
  end
  local available = math.max(math.max(width - (columns + 1), 0), columns)
  while true do
    local sum = 0
    for _, w in ipairs(widths) do
      sum = sum + w
    end
    if sum <= available then
      break
    end
    -- `max_by_key` keeps the last of equal widths.
    local widest = 1
    for c = 1, columns do
      if widths[c] >= widths[widest] then
        widest = c
      end
    end
    if widths[widest] <= 1 then
      break
    end
    widths[widest] = widths[widest] - 1
  end
  local border = S.fg(S.DEFAULT, DIM)
  local function rule(left, mid, right)
    local parts = {}
    for c, w in ipairs(widths) do
      parts[c] = string.rep("─", w)
    end
    return { segs = { { x = x, text = left .. table.concat(parts, mid) .. right, style = border } } }
  end
  self.laid.rows[#self.laid.rows + 1] = rule("┌", "┬", "┐")
  for r, row in ipairs(cells) do
    if r > 1 then
      self.laid.rows[#self.laid.rows + 1] = rule("├", "┼", "┤")
    end
    local wrapped = {}
    local lines = 1
    for c = 1, columns do
      wrapped[c] = wrap_ranges(row[c], widths[c], "Word", cell_cols, cell_is)
      if c == 1 then
        lines = #wrapped[c]
      else
        lines = math.max(lines, #wrapped[c])
      end
    end
    for line = 1, lines do
      local height = nil
      for c = 1, columns do
        local part = wrapped[c][line]
        if part then
          local h = line_height(row[c], part[1], part[2], widths[c])
          height = height and math.max(height, h) or h
        end
      end
      height = height or 1
      local text = {}
      local border_segs = {}
      local cx = x
      for c = 1, columns do
        border_segs[#border_segs + 1] = { x = cx, text = "│", style = border }
        local part = wrapped[c][line]
        if part then
          for _, seg in ipairs(self:line(row[c], part[1], part[2], cx + 1, widths[c], height)) do
            text[#text + 1] = seg
          end
        end
        cx = cx + widths[c] + 1
      end
      border_segs[#border_segs + 1] = { x = cx, text = "│", style = border }
      for h = 0, height - 1 do
        local row_segs = {}
        for _, seg in ipairs(border_segs) do
          row_segs[#row_segs + 1] = seg
        end
        if h == math.floor(height / 2) then
          for _, seg in ipairs(text) do
            row_segs[#row_segs + 1] = seg
          end
          text = {}
          stable_sort_by_x(row_segs)
        end
        self.laid.rows[#self.laid.rows + 1] = { segs = row_segs }
      end
    end
  end
  self.laid.rows[#self.laid.rows + 1] = rule("└", "┴", "┘")
end

function Ctx:block(node, x, width)
  local kind = node.kind
  if kind == "Paragraph" then
    self:flow_runs(node.runs, x, width, "Left", "Word")
  elseif kind == "Heading" then
    self:heading(node.depth, node.runs, x, width, "Left")
  elseif kind == "Quote" then
    self:quote(node.quote, node.blocks, x, width)
  elseif kind == "Code" then
    local lang = node.lang and node.lang:lower()
    local math_fence = node.first_line == nil
      and (lang == "math" or lang == "tex" or lang == "latex" or lang == "katex")
    if not math_fence or not self:display_math(M.math_href(node.text, true), node.text, x, width) then
      self:code(node.text, node.lang, node.first_line, x, width)
    end
  elseif kind == "List" then
    self:list(node.start, node.items, node.tight, x, width)
  elseif kind == "Table" then
    self:table(node.head, node.rows, x, width)
  elseif kind == "Figures" then
    self:figures(node.images, x, width)
  elseif kind == "DisplayMath" then
    local run = node.run
    if run.math and self:display_math(run.math, run.text, x, width) then
      return
    end
    self:flow_runs({ run }, x, width, "Left", "Word")
  elseif kind == "Centered" then
    local lines = util.lines(node.content)
    local depth, title
    if #lines == 1 then
      depth, title = heading_match(lines[1])
    end
    if depth then
      -- A lone heading keeps a heading's spacing.
      self:heading(depth, { { text = title, style = S.DEFAULT, link_suffix = "None" } }, x, width, "Center")
    else
      self:centered(node.content, x, width)
    end
  elseif kind == "Footnote" then
    local marker = "[" .. node.label .. "]"
    local marker_width = 0
    for _, ch in ipairs(util.chars(marker)) do
      marker_width = marker_width + char_width(ch)
    end
    self:hanging(marker, marker_width, node.blocks, x, width, true)
  elseif kind == "Definitions" then
    self:children(node.blocks, x, width, false)
  elseif kind == "Definition" then
    self:children(node.blocks, x + 4, math.max(width - 4, 1), true)
  elseif kind == "Rule" then
    self.laid.rows[#self.laid.rows + 1] = { segs = { { x = x, text = string.rep("─", width), style = S.fg(S.DEFAULT, DIM) } } }
  end
end

--- Blocks inside a list item or quote, a blank row apart when `spaced`.
function Ctx:children(blocks, x, width, spaced)
  for i, node in ipairs(blocks) do
    if i > 1 and spaced then
      self:blank()
    end
    self:block(node, x, width)
  end
end

--- Whether a top-level block has a blank row above as well as below.
local function spaced_above(node)
  if node.kind == "Heading" or node.kind == "Figures" then
    return true
  elseif node.kind == "Centered" then
    local lines = util.lines(node.content)
    return #lines == 1 and heading_match(lines[1]) ~= nil
  end
  return false
end

--- Lays out a reader page (render.rs `layout_reader`, without a reader font).
--- `opts`: colors, link_urls, image_sizes, cell, max_image_rows.
function M.layout(markdown, width, opts)
  local ctx = setmetatable({
    laid = { rows = {}, figures = {}, text = {}, links = {}, hidden_link_urls = {}, headings = {} },
    image_sizes = opts.image_sizes or function()
      return nil
    end,
    colors = opts.colors,
    link_urls = opts.link_urls or M.LinkUrls.Show,
    cell = opts.cell or { 8, 16 },
    max_image_rows = opts.max_image_rows or 28,
    quote_depth = 0,
  }, Ctx)
  -- Not in leaf: each top-level block's rows, and the blocks in
  -- `opts.revealed` laid out as the Markdown they came from.
  ctx.laid.blocks = {}
  local found = parse_with_offsets(markdown, true, ctx.link_urls)
  for i, pair in ipairs(found) do
    local node = pair[1]
    if spaced_above(node) then
      ctx:blank()
    end
    local first = #ctx.laid.rows
    if opts.revealed and opts.revealed[i] then
      local stop = found[i + 1] and found[i + 1][2] or #markdown
      local source = markdown:sub(pair[2] + 1, stop):gsub("%s+$", "")
      local function original(href)
        return opts.original and opts.original(href)
      end
      local scheme = IMAGE_SCHEME:gsub("%-", "%%-")
      -- A diagram's image stands on lines of its own that the core added.
      source = source:gsub("\n?!%[%]%((" .. scheme .. "mermaid%-%d+)%)\n?", original)
      source = source:gsub("!%[%]%((" .. scheme .. "[^)]+)%)", original)
      ctx:code(source, "markdown", nil, 0, width)
    else
      ctx:block(node, 0, width)
    end
    ctx.laid.blocks[i] = { first = first, last = #ctx.laid.rows - 1, kind = node.kind, depth = node.depth }
    ctx:blank()
  end
  return ctx.laid
end

M.parse = parse
M.wrap_ranges = wrap_ranges

return M
