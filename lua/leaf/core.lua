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
  uint32_t leaf_doc_open(const char *ptr, size_t len, const char *dir, size_t dir_len, bool diagrams);
  void leaf_doc_close(uint32_t id);
  char *leaf_doc_markdown(uint32_t id);
  char *leaf_image_size(uint32_t id, const char *href, size_t len);
  char *leaf_doc_source(uint32_t id, const char *href, size_t len);
  char *leaf_figure(uint32_t id, const char *args, size_t len);
  void leaf_remote(const char *url, size_t url_len, const char *bytes, size_t len);
]])

local function lib_name()
  if jit.os == "OSX" then
    return "libleafcore.dylib"
  elseif jit.os == "Windows" then
    return "leafcore.dll"
  end
  return "libleafcore.so"
end

local function load_core()
  local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h")
  local name = lib_name()
  local candidates = {}
  if vim.env.LEAF_CORE_LIB and vim.env.LEAF_CORE_LIB ~= "" then
    candidates[#candidates + 1] = vim.env.LEAF_CORE_LIB
  end
  candidates[#candidates + 1] = root .. "/lib/" .. name
  candidates[#candidates + 1] = root .. "/target/release/" .. name
  candidates[#candidates + 1] = root .. "/target/debug/" .. name

  local stat = (vim.uv or vim.loop).fs_stat
  for _, path in ipairs(candidates) do
    if stat(path) then
      return ffi.load(path)
    end
  end

  error(
    "leaf.nvim: native library '"
      .. name
      .. "' not found. Build it with `cargo build --release` "
      .. "(searched: "
      .. table.concat(candidates, ", ")
      .. ")"
  )
end

local lib = load_core()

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

--- A document's images (markdown.rs `localize` and `diagrams`). Returns a
--- handle and the Markdown to lay out.
function M.doc_open(markdown, dir, diagrams)
  local id = lib.leaf_doc_open(markdown, #markdown, dir, #dir, diagrams)
  return id, take(lib.leaf_doc_markdown(id))
end

function M.doc_close(id)
  lib.leaf_doc_close(id)
end

--- `{ width, height }` in pixels, or nil.
--- The Markdown an image or Mermaid diagram href came from, or "".
function M.doc_source(id, href)
  return take(lib.leaf_doc_source(id, href, #href))
end

function M.image_size(id, href)
  return vim.json.decode(take(lib.leaf_image_size(id, href, #href)), { luanil = { object = true } })
end

--- The upload viewer.rs `draw_figures` makes for part of a figure:
--- `{ width, height, cols, rows, data }`, or nil.
function M.figure(id, args)
  local json = vim.json.encode(args)
  local out = vim.json.decode(take(lib.leaf_figure(id, json, #json)), { luanil = { object = true } })
  return out ~= vim.NIL and out or nil
end

--- Hands over a downloaded image's bytes, or nil when the download failed.
function M.remote(url, bytes)
  lib.leaf_remote(url, #url, bytes, bytes and #bytes or 0)
end

return M
