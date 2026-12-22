-- Run from dotfiles with -u NONE -i NONE -n -l. An optional first argument selects a
-- different config for a like-for-like comparison with the same plugin.
local api, fn = vim.api, vim.fn
-- Keep the installed configuration out of the baseline run.
vim.opt.rtp:remove(fn.stdpath("config"))
vim.opt.rtp:prepend(arg[1] or (fn.getcwd() .. "/home/.config/nvim"))
vim.opt.rtp:append(fn.stdpath("data") .. "/lazy/nvim-scrollbar")
require("plugins.scrollbar").config()

local scheduler = require("scrollbar.scheduler")
local w, b = api.nvim_get_current_win(), api.nvim_get_current_buf()
local count, moves, changes = 50000, 50, 3000
local contents = vim.env.SCROLLBAR_LONG and ("words "):rep(39) or "foo"
vim.wo.wrap = true
api.nvim_buf_set_lines(b, 0, -1, false, fn["repeat"]({ contents }, count))
local marks = {}
for i = 0, changes - 1 do
  marks[i + 1] = { line = math.floor(i * count / changes), type = "GitAdd" }
end
require("scrollbar.shared.store").set("gitsigns", b, marks)
local renderer = require("scrollbar.renderer")
local function settle()
  vim.cmd.redraw()
  vim.wait(40)
  api.nvim_exec_autocmds("SafeState", {})
  vim.wait(40)
  scheduler.flush()
  vim.cmd.redraw()
  assert(
    vim.wait(5000, function()
      local bar = renderer.get_state(w)
      local geometry = package.loaded["config.scrollbar.geometry"]
      return bar and not (geometry and geometry.measuring and geometry.measuring(w))
    end, 5),
    "scrollbar measurements did not finish"
  )
end
settle()
vim.cmd("normal! 45000Gzz")
scheduler.invalidate_window(w)
settle()
assert(renderer.get_state(w), "scrollbar missing")
local measure, full, max_lines = api.nvim_win_text_height, 0, 0
api.nvim_win_text_height = function(win, opts)
  local length = (opts.end_row or count - 1) - (opts.start_row or 0) + 1
  if length == count and not opts.max_height then
    full = full + 1
  end
  max_lines = math.max(max_lines, length)
  return measure(win, opts)
end

local times = {}
for i = 1, moves do
  api.nvim_win_set_cursor(w, { 45000 + i, 0 })
  vim.cmd.redraw()
  local start = vim.uv.hrtime()
  api.nvim_exec_autocmds("CursorMoved", {})
  scheduler.flush()
  times[i] = (vim.uv.hrtime() - start) / 1e6
  vim.wait(1)
end
api.nvim_win_text_height = measure
table.sort(times)
print(
  ("%d lines, %d marks, %d moves. Median %.3f ms, p95 %.3f ms, %d full height scans, longest range %d lines."):format(
    count,
    changes,
    moves,
    times[math.ceil(moves / 2)],
    times[math.ceil(moves * 0.95)],
    full,
    max_lines
  )
)
