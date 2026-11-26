local M = {}

--- Options: `max_width`, the reading column's width (leaf's `reader.max_width`).
function M.setup(opts)
  local viewer = require("leaf.viewer")
  viewer.config = vim.tbl_extend("force", viewer.config, opts or {})
end

--- Turns the current window into the reader for its Markdown buffer.
function M.open()
  return require("leaf.viewer").open()
end

return M
