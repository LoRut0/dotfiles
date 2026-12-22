-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

if vim.g.vscode then
	require("config.vscode-keymaps")
	return
end

vim.keymap.set("n", "<leader>h", function()
	Snacks.win({
		title = " Shortcut Cheat Sheet ",
		text = vim.fn.readfile(vim.fn.stdpath("config") .. "/CHEATSHEET.md"),
		bo = { filetype = "markdown" },
		enter = true,
		wo = { wrap = true, linebreak = true },
		keys = { q = "close", ["<Esc>"] = "close" },
	})
end, { desc = "Shortcut Cheat Sheet" })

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

vim.keymap.set("n", "gb", function() require("config.diff_navigation").move(-1) end, { desc = "Go Back" })
vim.keymap.set("n", "gB", function() require("config.diff_navigation").move(1) end, { desc = "Go Forward" })
require("config.diff_view").map_hunks()

for tab = 1, 10 do
	for _, prefix in ipairs({ "<leader><Tab>", "<leader>tab" }) do
		vim.keymap.set("n", prefix .. (tab % 10), tab .. "gt", { desc = "Go to Tab " .. tab })
	end
end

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
