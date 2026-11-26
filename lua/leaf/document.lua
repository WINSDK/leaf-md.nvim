-- Port of the text steps of leaf src/markdown.rs `document`: the Markdown
-- the reader lays out, from a file's text.
local core = require("leaf.core")
local util = require("leaf.util")

local M = {}

--- 0-based, half-open byte slice.
local function sub0(s, from, to)
  return s:sub(from + 1, to)
end

--- FRONT_MATTER: `\A(?:---\r?\n(?s:.*?)\r?\n(?:---|\.\.\.)|\+\+\+\r?\n(?s:.*?)\r?\n\+\+\+)[ \t]*(?:\r?\n|\z)`
--- removed from the start of `text`.
function M.strip_front_matter(text)
  local fence = text:sub(1, 3)
  local closers
  if fence == "---" then
    closers = { "---", "..." }
  elseif fence == "+++" then
    closers = { "+++" }
  else
    return text
  end
  local open = text:match("^...\r?\n")
  if not open then
    return text
  end
  -- The body may be empty, so the closing line's newline can be the opening's.
  local pos = #open
  while pos <= #text do
    local nl = text:find("\n", pos, true)
    if not nl then
      return text
    end
    local line_start = nl + 1
    for _, closer in ipairs(closers) do
      if text:sub(line_start, line_start + 2) == closer then
        local rest = text:sub(line_start + 3)
        local tail = rest:match("^[ \t]*\r?\n") or rest:match("^[ \t]*$")
        if tail then
          return rest:sub(#tail + 1)
        end
      end
    end
    pos = nl + 1
  end
  return text
end

--- math.rs `normalize`: `\(..\)` and `\[..\]` become dollar math.
function M.normalize(markdown)
  if not markdown:find("\\(", 1, true) and not markdown:find("\\[", 1, true) then
    return markdown
  end
  local edits = {}
  local open = nil
  for _, ev in ipairs(core.events(markdown, false)) do
    local kind, start = ev[1], ev[2]
    if kind == "Text" and start >= 1 and start < #markdown then
      local delimiter = sub0(markdown, start - 1, start + 1)
      if (delimiter == "\\(" or delimiter == "\\[") and open == nil then
        open = { start - 1, delimiter == "\\[" }
      elseif delimiter == "\\)" or delimiter == "\\]" then
        local display = delimiter == "\\]"
        if open and open[2] == display then
          local at = open[1]
          local tex = sub0(markdown, at + 2, start - 1)
          if util.trim(tex) ~= "" then
            local dollars = display and "$$" or "$"
            local after_open, before_close
            if display then
              after_open, before_close = at + 2, start - 1
            else
              -- LaTeX allows spaces next to inline delimiters.
              local inner = util.trim(tex)
              local content = at + 2 + #tex - #util.trim_start(tex)
              after_open, before_close = content, content + #inner
            end
            edits[#edits + 1] = { at, after_open, dollars }
            edits[#edits + 1] = { before_close, start + 1, dollars }
          end
          open = nil
        end
      end
    elseif kind == "E" then
      local name = ev[4][1]
      if
        name == "Paragraph"
        or name == "Heading"
        or name == "Item"
        or name == "TableCell"
        or name == "DefinitionListTitle"
        or name == "DefinitionListDefinition"
      then
        open = nil
      end
    end
  end
  if #edits == 0 then
    return markdown
  end
  local out = {}
  local at = 0
  for _, edit in ipairs(edits) do
    out[#out + 1] = sub0(markdown, at, edit[1])
    out[#out + 1] = edit[3]
    at = edit[2]
  end
  out[#out + 1] = sub0(markdown, at, #markdown)
  return table.concat(out)
end

--- The Markdown leaf lays out for a file's bytes.
function M.from_bytes(bytes)
  local text = core.lossy(bytes)
  if util.starts_with(text, "---") or util.starts_with(text, "+++") then
    text = M.strip_front_matter(text)
  end
  return M.normalize(text)
end

return M
