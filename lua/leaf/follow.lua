-- Port of leaf src/follow.rs: where a link leads from the document at `doc`.
-- Returns "web", url or "open", path, or nil and why it leads nowhere.
local M = {}

local SEARCH_LIMIT = 20000

local function has_scheme(url)
  local scheme = url:match("^([^:]*):")
  return scheme ~= nil and #scheme > 1 and scheme:match("^%a[%w+.%-]*$") ~= nil
end

--- A relative link from `dir`, without its `#fragment` or `?query`, decoded.
local function relative(link, dir)
  local path = link:gsub("[#?].*$", "")
  path = path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  if path:sub(1, 1) ~= "/" then
    path = dir .. "/" .. path
  end
  return vim.fs.normalize(path)
end

local function url_target(url, dir)
  url = vim.trim(url)
  if url == "" or url:sub(1, 1) == "#" then
    return nil, "that link points within this page"
  end
  local lower = url:lower()
  for _, scheme in ipairs({ "http://", "https://", "mailto:" }) do
    if lower:sub(1, #scheme) == scheme then
      return "web", url
    end
  end
  if has_scheme(url) then
    return nil, "leaf only follows web, mail and file links, not " .. url
  end
  if not dir then
    return nil, "a relative link only leads somewhere in a file on disk"
  end
  local path = relative(url, dir)
  if vim.fn.filereadable(path) == 1 then
    return "open", path
  end
  return nil, "there's no file at " .. path
end

--- `name` as a file name: notes without an extension are markdown.
local function with_extension(name)
  local file = name:match("[^/]*$")
  if file:match(".%.[^.]+$") then
    return name
  end
  return name .. ".md"
end

local function vault(dir)
  local at = dir
  while at do
    if vim.fn.isdirectory(at .. "/.obsidian") == 1 then
      return at
    end
    local parent = vim.fs.dirname(at)
    if parent == at then
      return nil
    end
    at = parent
  end
end

--- The file under `dir` whose path ends with `suffix`, fewest folders down.
local function search(dir, suffix, state)
  local folders = {}
  for name, kind in vim.fs.dir(dir) do
    state.seen = state.seen + 1
    if state.seen > SEARCH_LIMIT then
      return
    end
    if not (name:sub(1, 1) == "." or name == "node_modules" or name == "target") then
      local path = dir .. "/" .. name
      if kind == "directory" then
        folders[#folders + 1] = path
      elseif path:sub(-#suffix - 1) == "/" .. suffix then
        local depth = select(2, path:gsub("/", ""))
        if not state.found or depth < state.depth then
          state.found, state.depth = path, depth
        end
      end
    end
  end
  table.sort(folders)
  for _, folder in ipairs(folders) do
    search(folder, suffix, state)
  end
end

local function note(target, dir)
  local name = vim.trim(target:match("^[^#]*"))
  if name == "" then
    return nil, "that wikilink points within this note"
  end
  local wanted = with_extension(name)
  for _, candidate in ipairs({ dir .. "/" .. name, dir .. "/" .. wanted }) do
    if vim.fn.filereadable(candidate) == 1 then
      return "open", candidate
    end
  end
  local root = vault(dir) or dir
  local suffix = table.concat(vim.split(wanted, "/", { trimempty = true }), "/")
  local state = { seen = 0 }
  search(root, suffix, state)
  if state.found then
    return "open", state.found
  end
  return nil, "no note named " .. name .. " in " .. root
end

function M.resolve(link, doc)
  local dir = doc and doc ~= "" and vim.fs.dirname(vim.fn.fnamemodify(doc, ":p")) or nil
  if link.kind == "Url" then
    return url_target(link.dest, dir)
  end
  if not dir then
    return nil, "wikilinks only lead somewhere in a file on disk"
  end
  return note(link.dest, dir)
end

return M
