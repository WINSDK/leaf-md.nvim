-- Kitty graphics as leaf src/kitty.rs draws them: direct placements, put at
-- the cursor and moved by re-placing, with nothing written into the cells.
local M = {}

-- Bytes of base64 per escape sequence, as the protocol allows.
local CHUNK = 4096
-- Ids from here up, so the reader's images don't take another program's.
local FIRST_ID = 0x4C450000

local next_id = FIRST_ID

--- Sends an upload and returns its image: `{ id, cols, rows }`.
function M.upload(figure)
  next_id = next_id + 1
  local id = next_id
  local parts = {}
  local data = figure.data
  local count = math.max(math.ceil(#data / CHUNK), 1)
  for i = 1, count do
    local chunk = data:sub((i - 1) * CHUNK + 1, i * CHUNK)
    local more = i < count and 1 or 0
    if i == 1 then
      parts[#parts + 1] = string.format(
        "\27_Ga=t,f=32,o=z,s=%d,v=%d,i=%d,q=2,m=%d;",
        figure.width,
        figure.height,
        id,
        more
      )
    else
      parts[#parts + 1] = string.format("\27_Gm=%d;", more)
    end
    parts[#parts + 1] = chunk
    parts[#parts + 1] = "\27\\"
  end
  vim.api.nvim_ui_send(table.concat(parts))
  return { id = id, cols = figure.cols, rows = figure.rows }
end

function M.free(image)
  vim.api.nvim_ui_send(string.format("\27_Ga=d,d=I,i=%d,q=2\27\\", image.id))
end

--- kitty.rs `flush`: makes `wanted` (`{ image, x, y, width, height }` in
--- screen cells, 0-based) the images on screen. `placed` is what the last
--- flush placed, and is updated.
function M.flush(placed, wanted)
  local function key(list)
    local parts = {}
    for _, w in ipairs(list) do
      parts[#parts + 1] = table.concat({ w.image.id, w.x, w.y, w.width, w.height }, ",")
    end
    return table.concat(parts, ";")
  end
  if key(wanted) == key(placed.list or {}) then
    return
  end
  local out = { "\0277" }
  local seen = {}
  for _, w in ipairs(wanted) do
    -- Each showing of an image keeps its placement id, so re-placing one
    -- moves it rather than drawing it twice.
    seen[w.image.id] = (seen[w.image.id] or 0) + 1
    out[#out + 1] = string.format(
      "\27[%d;%dH\27_Ga=p,i=%d,c=%d,r=%d,z=0,C=1,p=%d,q=2\27\\",
      w.y + 1,
      w.x + 1,
      w.image.id,
      w.width,
      w.height,
      seen[w.image.id]
    )
  end
  out[#out + 1] = "\0278"
  local counted = {}
  for _, p in ipairs(placed.list or {}) do
    local id = p.image.id
    counted[id] = (counted[id] or 0) + 1
    local kept = seen[id] or 0
    if kept == 0 then
      if counted[id] == 1 then
        out[#out + 1] = string.format("\27_Ga=d,d=i,i=%d,q=2\27\\", id)
      end
    elseif counted[id] > kept then
      out[#out + 1] = string.format("\27_Ga=d,d=i,i=%d,p=%d,q=2\27\\", id, counted[id])
    end
  end
  placed.list = wanted
  vim.api.nvim_ui_send(table.concat(out))
end

return M
