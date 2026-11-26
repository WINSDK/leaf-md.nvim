-- The Rust engines in core/: the parser, HTML conversion, lexers and widths.
local ffi = require("ffi")

ffi.cdef([[
  void leaf_free(char *s);
  char *leaf_lossy(const char *ptr, size_t len);
  char *leaf_events(const char *ptr, size_t len, bool wikilinks);
  char *leaf_htmd(const char *ptr, size_t len);
  char *leaf_syntax(const char *code, size_t code_len, const char *hint, size_t hint_len);
  int32_t leaf_width(uint32_t c);
  uint32_t leaf_upper(uint32_t c, uint32_t *count);
  bool leaf_is_whitespace(uint32_t c);
]])

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h")
local lib = ffi.load(root .. "/core/target/release/libleafcore.so")

local M = {}

local function take(ptr)
  if ptr == nil then
    return nil
  end
  local s = ffi.string(ptr)
  lib.leaf_free(ptr)
  return s
end

function M.lossy(bytes)
  return take(lib.leaf_lossy(bytes, #bytes))
end

--- pulldown-cmark events: { kind, start, end, payload } with 0-based byte offsets.
function M.events(markdown, wikilinks)
  return vim.json.decode(take(lib.leaf_events(markdown, #markdown, wikilinks)), { luanil = { array = true } })
end

function M.htmd(html)
  return take(lib.leaf_htmd(html, #html))
end

--- One kind letter per character; empty when the block stays plain.
function M.syntax(code, hint)
  return take(lib.leaf_syntax(code, #code, hint, hint and #hint or 0))
end

local widths = {}
function M.width(cp)
  local w = widths[cp]
  if w == nil then
    w = lib.leaf_width(cp)
    widths[cp] = w
  end
  return w
end

local count = ffi.new("uint32_t[1]")
--- `char::to_uppercase`: the first character's code point and how many there are.
function M.upper(cp)
  local first = lib.leaf_upper(cp, count)
  return first, count[0]
end

local spaces = {}
function M.is_whitespace(cp)
  local w = spaces[cp]
  if w == nil then
    w = lib.leaf_is_whitespace(cp)
    spaces[cp] = w
  end
  return w
end

return M
