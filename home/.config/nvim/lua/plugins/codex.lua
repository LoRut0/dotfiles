local terminal
local draft = require("config.codex-draft")

local function links()
  require("config.chat_links").pick(terminal and terminal.buf)
end

local function toggle()
  if not terminal or not terminal:valid() then
    require("codex").open()
  elseif terminal:on_current_tab() then
    draft.before_hide()
    terminal:hide()
    vim.cmd.stopinsert()
  else
    vim.api.nvim_set_current_tabpage(vim.api.nvim_win_get_tabpage(terminal.win))
    draft.restored(terminal)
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
    { "<leader>ai", draft.focus_input, mode = { "n", "i", "x" }, desc = "Focus Codex input" },
    { "<leader>ac", draft.toggle_controls, desc = "Focus Codex controls" },
    { "<leader>al", links, desc = "Open Codex Links" },
    { "<leader>ax", toggle, desc = "Toggle Codex" },
    { "<leader>ab", "<cmd>CodexHere<cr>", desc = "Add current file to Codex" },
    { "<leader>as", ":<C-U>'<,'>CodexHere<cr>", mode = "x", desc = "Add selection range to Codex" },
  },
  config = function(_, opts)
    local codex = require("codex")
    codex.setup(opts)
    vim.api.nvim_create_user_command("CodexHere", draft.reference, { range = true, nargs = "?" })
  end,
  opts = {
    codex = {
      args = {
        "--no-alt-screen",
        "-c",
        "tui.vim_mode_default=true",
        -- Neovim brackets pastes. Rapid /command + Enter must stay keystrokes.
        "-c",
        "disable_paste_burst=true",
        -- A composer-only alias lets the draft submit without pressing Enter in a dialog.
        "-c",
        'tui.keymap.composer.submit=["enter","f12"]',
      },
    },
    term = {
      override = function(cmd, opts)
        return require("config.codex-terminal").open(cmd, opts)
      end,
      auto_insert = false,
      start_insert = false,
      env = {
        CODEX_DRAFT_SERVER = vim.v.servername,
        VISUAL = vim.fn.shellescape(vim.v.progpath) .. " -u NONE -i NONE -l " .. vim.fn.shellescape(
          vim.fn.stdpath("config") .. "/codex-draft-editor.lua"
        ),
      },
    },
    cwd = function()
      return vim.fn.getcwd(0)
    end,
    win = {
      enter = false,
      wo = { wrap = true },
      keys = {
        term_normal = false,
        gf = false,
        codex_controls = { "<Plug>(CodexNormalLeader)ac", draft.toggle_controls, mode = "t", desc = "Return to draft" },
        chat_links = { "<Plug>(CodexNormalLeader)al", links, mode = "t", desc = "Open Codex Links" },
        toggle_codex = { "<Plug>(CodexNormalLeader)ax", toggle, mode = "t", desc = "Toggle Codex" },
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
        vim.api.nvim_win_set_config(term.win, { focusable = false, mouse = false })
        draft.watch(term)
        local chat = vim.b[term.buf].codex_chat_buf
        if chat then
          term.buf = chat
          vim.api.nvim_win_set_buf(term.win, chat)
          draft.restored(term)
        else
          -- Neovim resets 'wrap' when the terminal job starts, after Snacks sets the window options.
          vim.api.nvim_create_autocmd("TermOpen", {
            group = term.augroup,
            buffer = term.buf,
            once = true,
            callback = function()
              vim.wo[term.win].wrap = true
              draft.attach(term)
              require("config.chat_links").attach(term.buf, vim.b[term.buf].snacks_terminal.cwd, term.passthrough)
            end,
          })
        end
        vim.api.nvim_create_autocmd("WinLeave", {
          group = term.augroup,
          buffer = term.buf,
          callback = function()
            if term.passthrough and term.passthrough() then
              return
            end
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
