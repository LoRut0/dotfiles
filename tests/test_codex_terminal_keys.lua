-- Run from the dotfiles root: nvim -u NONE -i NONE -l tests/test_codex_terminal_keys.lua
-- Use a real Neovim input loop: synchronous feedkeys in -l does not enter Terminal mode.
local socket = vim.fn.tempname()
local child = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--listen", socket })
local channel
local ok, err = xpcall(function()
  assert(vim.wait(2000, function()
    if not vim.uv.fs_stat(socket) then
      return false
    end
    local connected, result = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
    if connected and result > 0 then
      channel = result
      return true
    end
  end))
  local function rpc(code, ...)
    return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... })
  end
  local script = vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))
  local root = vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(script)), "home/.config/nvim")
  rpc(
    [[
    local api = vim.api
    vim.opt.runtimepath:prepend(...)
    vim.g.mapleader = "\\"
    vim.o.timeoutlen = 150
    local draft = require("config.codex-draft")
    vim.keymap.set({ "n", "i", "x" }, "<leader>ai", draft.focus_input)
    _G.editor = api.nvim_get_current_win()
    vim.cmd.vnew()
    local term = {
      win = api.nvim_get_current_win(),
      buf = api.nvim_get_current_buf(),
      valid = function(self) return api.nvim_win_is_valid(self.win) end,
      on_current_tab = function() return true end,
      focus = function(self) api.nvim_set_current_win(self.win) end,
    }
    _G.chat = term.buf
    _G.received = ""
    local channel = api.nvim_open_term(chat, { on_input = function(_, _, _, bytes)
      received = received .. bytes
    end })
    -- A virtual terminal has no PTY job channel for the draft's Ctrl+E request.
    local chan_send = api.nvim_chan_send
    api.nvim_chan_send = function(id, data)
      if id == 0 and data == string.char(5) then return end
      return chan_send(id, data)
    end
    _G.paint = function(footer)
      api.nvim_chan_send(channel, "\27[2J\27[5;1H  " .. footer .. "\27[2;1H")
    end
    paint("? for shortcuts   INSERT · ⚠ warning")
    local h = api.nvim_win_get_height(term.win)
    term.screen = { pending = "", frame = {
      width = api.nvim_win_get_width(term.win), height = h, first = h - 3, last = h - 2,
    } }
    draft.attach(term)
    term.on_frame(term.screen.frame)
    _G.repaint = function(kind)
      local band
      if kind ~= "dialog" then
        band = { width = api.nvim_win_get_width(term.win), height = h, first = h - 4, last = h - 2,
          empty = kind == "empty" }
      end
      term.screen.frame = band
      term.on_frame(band)
    end
    vim.defer_fn(function() draft.toggle_controls() end, 50)
  ]],
    root
  )
  local function wait_for(code, timeout)
    local ready = vim.wait(timeout or 2000, function()
      return rpc(code)
    end, 10)
    assert(ready, code)
  end
  local function send(keys)
    vim.rpcrequest(channel, "nvim_input", keys)
  end

  wait_for([[return vim.fn.mode() == "t"]])
  rpc([[vim.o.timeoutlen = 3000]])
  send([=[\]=])
  wait_for([=[return received == "\\"]=], 500)
  send([=[ai\ac\al\ax]=])
  wait_for([=[return received == "\\ai\\ac\\al\\ax"]=])
  rpc([[vim.o.timeoutlen = 150; received = ""; paint("Vim: Normal")]])
  wait_for([[return vim.tbl_contains(vim.api.nvim_buf_get_lines(chat, 0, -1, false), "  Vim: Normal")]])
  send([=[\az]=])
  wait_for([[return received == "az"]])
  vim.wait(160)
  send([=[\a]=])
  wait_for([[return received == "aza"]])
  rpc([[received = ""; paint("? for shortcuts   NORMAL · ⚠ warning")]])
  wait_for([[
    return vim.tbl_contains(vim.api.nvim_buf_get_lines(chat, 0, -1, false), "  ? for shortcuts   NORMAL · ⚠ warning")
  ]])
  vim.wait(160)
  -- Send the shortcut as individual keystrokes, with editing text queued immediately after it.
  send([=[\]=])
  send("a")
  send("ifocused")
  wait_for([[
    return vim.fn.bufname():match("^codex%-draft://") ~= nil
      and vim.fn.mode() == "i" and vim.api.nvim_get_current_line() == "focused"
  ]])
  assert(rpc([[return received == ""]]), "Shortcut keys leaked into the native input")
  rpc([[vim.o.timeoutlen = 3000]])
  send([=[\]=])
  wait_for([=[return vim.api.nvim_get_current_line() == "focused\\"]=], 500)
  send([=[ai\ac\al\ax]=])
  wait_for([=[return vim.api.nvim_get_current_line() == "focused\\ai\\ac\\al\\ax"]=])
  rpc([[require("config.codex-draft").exchange(""); repaint("empty")]])
  send("/path")
  wait_for([=[return vim.api.nvim_get_current_line() == "focused\\ai\\ac\\al\\ax/path"]=])
  local function clear()
    rpc([[vim.api.nvim_buf_set_lines(0, 0, -1, false, {""}); received = ""]])
  end
  clear()
  send("<C-v>/tmp")
  wait_for([[return vim.api.nvim_get_current_line() == "/tmp"]])
  clear()
  send("/model<CR>")
  wait_for([[return vim.fn.mode() == "t" and received == "/model\r"]])
  -- The CLI can finish an older idle frame just before painting the picker.
  rpc([[repaint("empty")]])
  assert(rpc([[return vim.fn.mode() == "t"]]), "Returned before the picker opened")
  rpc([[repaint("command"); repaint("dialog")]])
  assert(rpc([[return vim.fn.mode() == "t"]]), "Lost the native picker")
  rpc([[repaint("empty")]])
  local empty_draft = [[
    return vim.fn.mode() == "i" and vim.bo.filetype == "codexdraft" and vim.api.nvim_get_current_line() == ""
  ]]
  wait_for(empty_draft)
  clear()
  send("/")
  wait_for([[return received == "/" and vim.fn.mode() == "t"]])
  rpc([[repaint("empty")]])
  assert(rpc([[return vim.fn.mode() == "t"]]), "An old frame closed the menu")
  rpc([[repaint("command")]])
  send("<BS>")
  wait_for([[return #received == 2]])
  rpc([[repaint("empty")]])
  wait_for(empty_draft)
  clear()
  send("/<BS>")
  wait_for([[return #received == 2]])
  rpc([[repaint("empty")]])
  wait_for(empty_draft)

  -- The native input may have changed independently of the visible draft.
  rpc([[repaint("command")]])
  send("/")
  wait_for([[return vim.bo.filetype == "codexdraft" and vim.api.nvim_get_current_line() == "/"]])
  clear()
  rpc([[repaint("empty")]])
  send("/status<CR>")
  wait_for([[return received == "/status\r"]])
  rpc([[repaint("dialog"); vim.api.nvim_set_current_win(editor)]])
  rpc([[repaint("empty")]])
  wait_for([[
    return vim.fn.bufwinid("codex-draft://" .. chat) > 0 and vim.api.nvim_get_current_win() == editor
  ]])
  rpc([[require("config.codex-draft").toggle_controls()]])
  wait_for([[return vim.fn.mode() == "t"]])
  rpc([[repaint("command"); repaint("empty")]])
  assert(rpc([[return vim.fn.mode() == "t"]]), "Manual native input returned automatically")
end, debug.traceback)
if channel then
  vim.fn.chanclose(channel)
end
child:kill(15)
child:wait()
assert(ok, err)
print("Codex native terminal shortcut checks passed")
