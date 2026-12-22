return {
  "folke/snacks.nvim",
  opts = function(_, opts)
    local keys = opts.dashboard and opts.dashboard.preset and opts.dashboard.preset.keys
    if not keys or vim.g.vscode then
      return
    end
    for i, key in ipairs(keys) do
      if key.key == "s" then
        table.insert(keys, i + 1, { icon = "󰉋 ", key = "w", desc = "Workspaces", action = ":WList" })
        break
      end
    end
  end,
}
