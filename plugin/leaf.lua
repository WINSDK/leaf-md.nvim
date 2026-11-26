vim.api.nvim_create_user_command("Leaf", function()
  require("leaf").open()
end, { desc = "Read the current Markdown buffer as leaf shows it" })
