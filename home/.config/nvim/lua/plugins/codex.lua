local terminal

local function toggle()
  if not terminal or not terminal:valid() then
    require("codex").open()
  elseif terminal:on_current_tab() then
    terminal:hide()
  else
    terminal:focus()
  end
end

return {
  "dimfeld/codex.nvim",
  dependencies = { "folke/snacks.nvim" },
  cond = function()
    return not vim.g.vscode
  end,
  cmd = { "Codex", "CodexHere" },
  keys = {
    { "<leader>ax", toggle, desc = "Toggle Codex" },
    { "<leader>ab", "<cmd>CodexHere<cr>", desc = "Add current file to Codex" },
    { "<leader>as", ":'<,'>CodexHere<cr>", mode = "x", desc = "Add selection range to Codex" },
  },
  opts = {
    cwd = function()
      return vim.fn.getcwd(0)
    end,
    win = {
      wo = { wrap = true },
      keys = {
        term_normal = false,
        toggle_codex = { "<leader>ax", "hide", mode = "t", desc = "Toggle Codex" },
      },
      on_buf = function(term)
        if vim.bo[term.buf].buftype == "terminal" then
          -- Snacks opens the split before resizing it. Keep the live terminal
          -- out of that intermediate width so Neovim preserves its painted cells.
          local chat = term.buf
          term.buf = vim.api.nvim_create_buf(false, true)
          vim.bo[term.buf].bufhidden = "wipe"
          vim.b[term.buf].codex_chat_buf = chat
        end
      end,
      on_win = function(term)
        terminal = term
        local chat = vim.b[term.buf].codex_chat_buf
        if chat then
          term.buf = chat
          vim.api.nvim_win_set_buf(term.win, chat)
        else
          -- Neovim resets 'wrap' when the terminal job starts, after Snacks sets the window options.
          vim.api.nvim_create_autocmd("TermOpen", {
            group = term.augroup,
            buffer = term.buf,
            once = true,
            callback = function()
              vim.wo.wrap = true
              require("config.codex-window").attach(term.buf)
            end,
          })
        end
        vim.api.nvim_create_autocmd("WinLeave", {
          group = term.augroup,
          buffer = term.buf,
          callback = function()
            local last = vim.api.nvim_buf_line_count(term.buf)
            -- Codex parks its cursor above the footer. Neovim tails a terminal from its last line.
            if vim.fn.line("w$") == last then
              vim.api.nvim_win_set_cursor(0, { last, 0 })
            end
          end,
        })
      end,
    },
  },
}
