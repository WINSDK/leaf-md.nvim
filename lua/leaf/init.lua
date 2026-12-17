local M = {}

--- Options: `max_width`, the reading column's width (leaf's `reader.max_width`);
--- `images`, Kitty graphics on or off; `typing_pause`, milliseconds without a
--- key in Insert mode before the reader redraws; `cursor`, a reading cursor
--- that `j` and `k` move.
function M.setup(opts)
  local viewer = require("leaf.viewer")
  viewer.config = vim.tbl_extend("force", viewer.config, opts or {})
end

--- Turns the current window into the reader for its Markdown buffer, or
--- back into the Markdown buffer when it is a reader.
function M.open()
  local viewer = require("leaf.viewer")
  local state = viewer.readers[vim.api.nvim_get_current_buf()]
  if state then
    return viewer.close(state)
  end
  return viewer.open()
end

return M
