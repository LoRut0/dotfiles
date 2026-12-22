return {
  {
    "folke/snacks.nvim",
    opts = {
      picker = {
        config = function(opts)
          if vim.wo.diff or opts.source == "lsp_definitions" then
            require("config.diff_navigation").configure_picker(opts)
          end
        end,
        sources = {
          grep = { config = require("config.arcadia").configure },
          grep_word = { config = require("config.arcadia").configure },
          files = { config = require("config.arcadia").configure },
        },
      },
    },
    keys = {
      {
        "<leader>ff",
        function()
          require("config.workspace_search").files(false)
        end,
        desc = "Find Workspace Files (local)",
      },
      {
        "<leader>fF",
        function()
          require("config.workspace_search").files(true)
        end,
        desc = "Find Workspace Files (Arcadia trunk)",
      },
      {
        "<leader>sg",
        function()
          require("config.workspace_search").grep(false)
        end,
        desc = "Grep Workspace (local)",
      },
      {
        "<leader>sG",
        function()
          require("config.workspace_search").grep(true)
        end,
        desc = "Grep Workspace (Arcadia trunk)",
      },
      {
        "<leader>sA",
        function()
          require("config.workspace_search").arcadia_folder()
        end,
        desc = "Grep Arcadia Folder (trunk)",
      },
    },
  },
}
