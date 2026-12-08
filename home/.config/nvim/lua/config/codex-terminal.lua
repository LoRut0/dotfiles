-- Snacks' supported override hook lets this one terminal observe its PTY output.
local M = {}
local terminals = {}
local api = vim.api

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
