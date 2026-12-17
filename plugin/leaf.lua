vim.api.nvim_create_user_command("Leaf", function()
  require("leaf").open()
end, { desc = "Toggle the leaf reader for the current Markdown buffer" })

-- The reader in a new split; the cursor stays in the Markdown, to edit it.
local function beside(split)
  return function()
    vim.cmd(split)
    require("leaf").open()
    vim.cmd.wincmd("p")
  end
end

vim.api.nvim_create_user_command("Vleaf", beside("rightbelow vsplit"), {
  desc = "Open the leaf reader in a split to the right of the Markdown buffer",
})
vim.api.nvim_create_user_command("Hleaf", beside("rightbelow split"), {
  desc = "Open the leaf reader in a split below the Markdown buffer",
})
