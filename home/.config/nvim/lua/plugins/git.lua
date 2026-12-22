return {
  "lewis6991/gitsigns.nvim",
  cmd = "Gitsigns",
  opts = function(_, opts)
    local on_attach = opts.on_attach
    opts.on_attach = function(buf)
      if on_attach and on_attach(buf) == false then
        return false
      end
      require("config.diff_view").map_hunks(buf, require("gitsigns").nav_hunk)
      -- Gitsigns installs its buffer cache immediately after on_attach.
      vim.schedule(function()
        if vim.api.nvim_buf_is_loaded(buf) then
          local root = vim.fs.root(vim.api.nvim_buf_get_name(buf), ".git")
          local review = require("config.diff_base")
          if root and review.get(root) then
            review.apply_git(buf, review.get(root))
          end
        end
      end)
    end
    vim.keymap.del("n", "<leader>uG")
    Snacks.toggle.get("git_signs"):map("<leader>ugs")
  end,
}
