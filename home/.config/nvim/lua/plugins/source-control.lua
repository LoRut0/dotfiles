local file_keys = {
  { "n", "d", function() require("diffview.actions").select_entry() end, { desc = "Open selected diff" } },
  { "n", "o", function() require("diffview.actions").goto_file_edit() end, { desc = "Edit working file" } },
}

return {
  "sindrets/diffview.nvim",
  dependencies = { "nvim-lua/plenary.nvim" },
  cond = function()
    return not vim.g.vscode
  end,
  cmd = { "DiffviewOpen", "DiffviewClose", "DiffviewFileHistory" },
  opts = {
    keymaps = { file_panel = file_keys, file_history_panel = vim.deepcopy(file_keys) },
    hooks = {
      diff_buf_win_enter = function(_, winid, ctx)
        vim.wo[winid].wrap = true
        vim.wo[winid].linebreak = true
        if ctx.layout_name == "diff2_horizontal" or ctx.layout_name == "diff2_vertical" then
          local view = require("diffview.lib").get_current_view()
          local layout = view and view.cur_layout
          if layout and layout.a and layout.b and layout.a:is_file_open() and layout.b:is_file_open() then
            require("config.diff_view").attach(layout.a.id, layout.b.id)
            local function revision(file)
              local types = require("diffview.vcs.rev").RevType
              if file.rev.type == types.LOCAL then
                return "LOCAL"
              end
              if file.rev.type == types.STAGE then
                return file.rev.stage == 0 and "index" or ":" .. file.rev.stage
              end
              return file.rev.commit
            end
            local a, b = layout.a.file, layout.b.file
            if revision(a) and revision(b) then
              require("config.diff_navigation").attach(layout.a.id, layout.b.id, {
                root = view.adapter.ctx.toplevel,
                vcs = "git",
                native = true,
                revisions = { revision(a), revision(b) },
                paths = { a.path, b.path },
              })
            end
          end
        end
      end,
    },
  },
}
