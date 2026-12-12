vim.api.nvim_create_user_command("Leaf", function()
  require("leaf").open()
end, { desc = "Toggle the leaf reader for the current Markdown buffer" })
