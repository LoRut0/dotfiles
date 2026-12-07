-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

if vim.g.vscode then
  require("config.vscode-keymaps")
  return
end

-- Free the UI prefix previously used by LazyVim's indent guides toggle.
vim.keymap.del("n", "<leader>ug")
Snacks.toggle.get("indent"):map("<leader>u|")
Snacks.util.on_module("which-key", function()
  require("which-key").add({ { "<leader>ug", group = "Git / Arc" } })
end)

local diff_base = require("config.diff_base")
Snacks.toggle({
  name = "Branch Diff Base",
  get = diff_base.enabled,
  set = function(enabled)
    if enabled ~= diff_base.enabled() then
      diff_base.select(false)
    end
  end,
  notify = false, -- Resolution is asynchronous and reports its own result.
}):map("<leader>ugb")
vim.keymap.set("n", "<leader>ugr", function()
  require("config.diff_base").select(true)
end, { desc = "Compare With Revision" })

vim.keymap.set("n", "gb", "<C-o>", { desc = "Go Back" })
vim.keymap.set("n", "gB", "<C-i>", { desc = "Go Forward" })

-- Make <Esc> exit terminal mode and return to Normal mode
vim.keymap.set("t", "<Esc>", [[<C-\><C-n>]], { desc = "Exit terminal mode" })
vim.keymap.set("n", "<leader>y", require("osc52").copy_operator, { expr = true })
vim.keymap.set("n", "<leader>yy", "<leader>c_", { remap = true })
vim.keymap.set("v", "<leader>y", require("osc52").copy_visual)

vim.keymap.set("n", "<leader>gs", function()
  require("config.source-control").open(false)
end, { desc = "Show Changes" })
Snacks.util.on_module("which-key", function()
  require("which-key").add({
    {
      "<leader>gs",
      real = true,
      desc = function()
        local vcs, scope = require("config.source-control").context()
        local root = vcs == "arc" and require("config.arcadia").find_root(scope) or scope
        local base = diff_base.get(root)
        return base and ("Changes against " .. base.label) or "Working Changes"
      end,
    },
  })
end)
vim.keymap.set("n", "<leader>gB", function()
  require("config.source-control").open(true)
end, { desc = "Branch Changes" })
