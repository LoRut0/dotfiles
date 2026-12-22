local M = {}
local api = vim.api
local ctrl_w = vim.keycode("<C-w>")
local esc = vim.keycode("<Esc>")
local mode_labels = { NORMAL = "Normal", INSERT = "Insert", REPLACE = "Replace" }

local function footer_mode(buf)
  -- Codex draws the footer below the prompt and can leave blank rows below it.
  -- Read only the live terminal screen, never the transcript above it.
  local last = api.nvim_buf_line_count(buf)
  local cursor = api.nvim_win_get_cursor(0)[1]
  local first = math.max(cursor, last - api.nvim_win_get_height(0))
  local lines = api.nvim_buf_get_lines(buf, first, last, false)
  for i = #lines, 1, -1 do
    local row = lines[i]:gsub("%s+$", "")
    if row ~= "" then
      if not row:match("^%s") then
        return nil
      end
      -- The live composer has a blank separator between its text and footer.
      local separated = false
      for j = i - 1, 1, -1 do
        if not lines[j]:find("%S") then
          separated = true
          break
        end
      end
      if not separated then
        return nil
      end
      -- The indicator is a complete footer field, optionally followed by a warning.
      for field in (row .. " · "):gmatch("(.-) · ") do
        -- Newer Codex versions show NORMAL instead of Vim: Normal.
        local label = field:match("^%s*(%u+)$") or field:match("  +(%u+)$")
        local mode = mode_labels[label] or field:match("^%s*Vim: (%a+)$") or field:match("  +Vim: (%a+)$")
        if mode then
          return mode
        end
      end
      return nil
    end
  end
end

function M.attach(buf, passthrough, on_input)
  -- Shadow the global terminal-mode exit mapping so the composer receives Esc.
  vim.keymap.set("t", "<Esc>", "<Esc>", { buffer = buf, nowait = true, desc = "Send Escape to Codex" })
  local tick, last_key, input_time
  local ns = api.nvim_create_namespace("codex-window-" .. buf)
  vim.on_key(function(key, typed)
    if key == typed and typed ~= "" and api.nvim_get_current_buf() == buf and api.nvim_get_mode().mode == "t" then
      tick = api.nvim_buf_get_changedtick(buf)
      last_key = typed
      input_time = vim.uv.hrtime()
      on_input(typed)
    end
  end, ns)
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      vim.on_key(nil, ns)
    end,
  })

  local function in_codex_normal_mode()
    if passthrough() then
      return false
    end
    local mode = footer_mode(buf)
    -- Terminal rendering is asynchronous. When the last input has not been
    -- painted, let Codex redraw before treating an old Normal footer as current.
    local recent = input_time and vim.uv.hrtime() - input_time < 150e6
    if recent and tick == api.nvim_buf_get_changedtick(buf) and (mode == "Normal" or last_key == esc) then
      local painted = vim.wait(120, function()
        return api.nvim_buf_get_changedtick(buf) ~= tick
      end, 2)
      mode = painted and footer_mode(buf) or nil
    end
    return not passthrough() and mode == "Normal"
  end

  -- Only the native Vim Normal footer enables the multi-key Neovim shortcuts.
  -- All other screens receive the leader immediately, including a lone backslash.
  local leader = vim.g.mapleader or "\\"
  vim.keymap.set("t", "<leader>", function()
    if in_codex_normal_mode() then
      api.nvim_feedkeys(vim.keycode("<Plug>(CodexNormalLeader)"), "im", false)
    else
      api.nvim_feedkeys(leader, "in", false)
    end
  end, { buffer = buf, nowait = true, desc = "Codex mode-aware leader" })
  vim.keymap.set("t", "<Plug>(CodexNormalLeader)", "<Nop>", { buffer = buf })

  vim.keymap.set("t", ":", function()
    if not in_codex_normal_mode() then
      api.nvim_feedkeys(":", "in", false)
      return
    end

    local win = api.nvim_get_current_win()
    -- Resume terminal input only if the command leaves this chat focused.
    api.nvim_create_autocmd("CmdlineLeave", {
      pattern = ":",
      once = true,
      callback = function()
        vim.schedule(function()
          if api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf and vim.fn.mode() == "n" then
            vim.cmd.startinsert()
          end
        end)
      end,
    })
    api.nvim_feedkeys(vim.keycode([[<C-\><C-n>:]]), "in", false)
  end, { buffer = buf, nowait = true, desc = "Neovim command line in Codex Vim Normal mode" })

  vim.keymap.set("t", "<C-w>", function()
    if not in_codex_normal_mode() then
      api.nvim_feedkeys(ctrl_w, "in", false)
      return
    end

    local key = vim.fn.getcharstr()
    if not passthrough() and key:match("^[hjklp]$") then
      vim.cmd.wincmd(key)
    else
      api.nvim_feedkeys(ctrl_w .. key, "in", false)
    end
  end, { buffer = buf, nowait = true, desc = "Navigate windows in Codex Vim Normal mode" })
end

return M
