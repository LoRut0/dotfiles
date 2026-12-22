-- Snacks' supported override hook lets this one terminal observe its PTY output.
local M = {}
local terminals = {}
local api = vim.api

-- Keep listening on the PTY buffer when Snacks hides the split. Only relay
-- Codex's OSC 7501 records, never arbitrary terminal output or prompt text.
local function zellij_attention(buf)
  if not vim.env.ZELLIJ or not api.nvim_ui_send then
    return
  end
  local active = {}
  local states = { idle = true, working = true, blocked = true, done = true, error = true }
  api.nvim_create_autocmd("TermRequest", {
    buffer = buf,
    desc = "Relay Codex status to Zellij",
    callback = function(ev)
      local sequence = ev.data.sequence
      if not vim.startswith(sequence, "\27]7501;") then
        return
      end
      -- Startup dialogs have independent records, including their own clear.
      local id = sequence:match(":id=[%w_./-]+$") or ""
      local report = sequence:sub(1, #sequence - #id)
      if report == "\27]7501;state=clear" then
        active[id] = nil
      else
        local state, suffix = report:match("^\27]7501;state=(%a+):app=codex(.*)$")
        if not states[state] or (suffix ~= "" and not suffix:match("^:kind=%a+$")) then
          return
        end
        active[id] = true
      end
      api.nvim_ui_send(sequence .. "\27\\")
    end,
  })
  api.nvim_create_autocmd({ "TermClose", "BufUnload" }, {
    buffer = buf,
    desc = "Clear remaining Codex status in Zellij",
    callback = function()
      for id in pairs(active) do
        api.nvim_ui_send("\27]7501;state=clear" .. id .. "\27\\")
      end
      active = {}
    end,
  })
end

local function use_split_background(buf)
  vim.b[buf].codex_terminal = true
  -- The stock OSC 11 handler reports black in dark mode. Codex derives the
  -- plan fill from this reply. Replace that handler once to avoid two replies.
  for _, handler in ipairs(api.nvim_get_autocmds({ event = "TermRequest" })) do
    if handler.group_name == "nvim.terminal" and handler.desc == "Handles OSC foreground/background color requests" then
      api.nvim_create_autocmd("TermRequest", {
        group = handler.group,
        desc = "Report the Codex split background for OSC 11",
        callback = function(ev)
          if ev.data and ev.data.sequence == "\27]11;?" and vim.b[ev.buf].codex_terminal then
            local bg = api.nvim_get_hl(0, { name = "NormalFloat", link = false }).bg
            local channel = vim.bo[ev.buf].channel
            if bg and channel ~= 0 then
              local rgb = ("%06x"):format(bg):gsub("(%x%x)(%x%x)(%x%x)", "%1%1/%2%2/%3%3")
              api.nvim_chan_send(channel, "\27]11;rgb:" .. rgb .. ev.data.terminator)
              return
            end
          end
          return handler.callback(ev)
        end,
      })
      api.nvim_del_autocmd(handler.id)
      break
    end
  end
end

function M.open(cmd, opts)
  -- Match codex.nvim's reuse policy even if the editor's cwd has changed.
  local id = vim.inspect(cmd)
  if terminals[id] and terminals[id]:buf_valid() then
    return terminals[id]:show()
  end
  local on_buf = opts.win.on_buf
  opts.win.on_buf = function(term)
    term.cmd = cmd
    vim.b[term.buf].snacks_terminal = { cmd = cmd, id = opts.count or 1, cwd = opts.cwd, env = opts.env }
    if on_buf then
      on_buf(term)
    end
  end
  local term = Snacks.win(opts.win)
  terminals[id] = term
  term:on("ExitPre", function()
    term:close()
  end)
  term:on("BufWipeout", function()
    terminals[id] = nil
    vim.schedule(function()
      term:close()
    end)
  end, { buf = true })
  term:on("TermClose", function()
    if vim.v.event.status == 0 then
      -- Let closing the terminal run the draft and transcript BufWipeout callbacks.
      term:close()
      vim.cmd.checktime()
    else
      vim.notify("Codex exited with code " .. vim.v.event.status, vim.log.levels.ERROR)
    end
  end, { buf = true, nested = true })
  term:show()
  term.screen = require("config.codex-screen").new(
    api.nvim_win_get_width(term.win),
    vim.fn.getwininfo(term.win)[1].height,
    function(state, kind)
      if term.on_status then
        term.on_status(state, kind)
      end
    end,
    function(frame)
      if term.on_frame then
        term.on_frame(frame)
      end
    end
  )
  api.nvim_buf_call(term.buf, function()
    use_split_background(term.buf)
    zellij_attention(term.buf)
    vim.fn.jobstart(cmd, {
      term = true,
      cwd = opts.cwd,
      env = opts.env,
      on_stdout = function(_, data)
        if term:valid() then
          term.screen:resize(api.nvim_win_get_width(term.win), vim.fn.getwininfo(term.win)[1].height)
        end
        term.screen:feed(table.concat(data, "\n"))
      end,
    })
  end)
  vim.cmd.nohlsearch()
  return term
end

return M
