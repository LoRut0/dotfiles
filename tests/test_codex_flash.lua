-- From the dotfiles root: nvim -u NONE -i NONE -l tests/test_codex_flash.lua
local api = vim.api
vim.opt.rtp:prepend(vim.fn.getcwd() .. "/home/.config/nvim")
vim.opt.rtp:prepend(vim.fn.stdpath("data") .. "/lazy/flash.nvim")
require("flash").setup()
local char = require("flash.plugins.char")
local errors = {}
vim.notify = function(msg, level)
  if level == vim.log.levels.ERROR then
    errors[#errors + 1] = msg
  end
end

local chat = api.nvim_get_current_buf()
local channel = api.nvim_open_term(chat, {})
require("config.codex-viewport").attach({ chat = chat, buf = api.nvim_create_buf(false, true) })
local function paint(bytes, ready)
  api.nvim_chan_send(channel, bytes)
  assert(vim.wait(1000, ready), "Terminal did not repaint")
  vim.cmd.redraw()
  vim.wait(10) -- Flash reports redraw failures via vim.schedule.
  assert(#errors == 0, table.concat(errors, "\n"))
end

paint(("abcdefg\r\n"):rep(110), function()
  return api.nvim_buf_line_count(chat) > 100
end)
api.nvim_win_set_cursor(0, { 90, 1 })
api.nvim_feedkeys("fd", "mx", false)
assert(char.visible() and api.nvim_win_get_cursor(0)[2] == 3)

-- /resume and /fork clear scrollback before painting the replacement session.
paint("\27[3J\27[2J\27[H", function()
  return api.nvim_buf_line_count(chat) < 90
end)
assert(not char.visible(), "Flash kept a motion from the previous transcript")

vim.cmd.vnew()
api.nvim_set_current_line("abcdefg")
api.nvim_feedkeys("fd", "mx", false)
assert(char.visible())
paint(("abcdefg\r\n"):rep(110), function()
  return api.nvim_buf_line_count(chat) > 100
end)
paint("\27[3J\27[2J\27[H", function()
  return api.nvim_buf_line_count(chat) < 90
end)
assert(char.visible(), "A background Codex reset cancelled an editor motion")
print("Codex Flash redraw checks passed")
