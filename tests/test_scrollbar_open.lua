-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_scrollbar_open.lua
local api, fn = vim.api, vim.fn
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
vim.opt.rtp:append(fn.stdpath("data") .. "/lazy/nvim-scrollbar")
require("plugins.scrollbar").config()
local scheduler, renderer = require("scrollbar.scheduler"), require("scrollbar.renderer")
local geometry = require("config.scrollbar.geometry")
local win = api.nvim_get_current_win()
local measure, hrtime = api.nvim_win_text_height, vim.uv.hrtime
local function bar()
  return renderer.get_state(win)
end
local function complete(buf)
  assert(
    vim.wait(4000, function()
      local s = bar()
      return s and s.source_buf == buf and not geometry.measuring(win)
    end, 5),
    "stuck measuring the file"
  )
  assert(bar().geometry.total_extent == measure(win, {}).all, "incorrect final extent")
end

local path = fn.tempname()
local long = ("word "):rep(48)
local count = 20000
assert(fn.writefile(fn["repeat"]({ long }, count), path) == 0)
local lines, blocks = 0, 0
api.nvim_win_text_height = function(w, opts)
  local n = (opts.end_row or api.nvim_buf_line_count(api.nvim_win_get_buf(w)) - 1) - (opts.start_row or 0) + 1
  if w == win and n > 1 then
    lines, blocks = lines + n, blocks + 1
  end
  return measure(w, opts)
end

-- Charge 3 ms per block for the first frame so even a fast machine must
-- yield. Do not rely on wall-clock timings for pass/fail.
local function first_frame()
  vim.cmd.redraw()
  lines, blocks = 0, 0
  vim.uv.hrtime = function()
    return hrtime() + blocks * 3000000
  end
  scheduler.invalidate_window(win)
  scheduler.flush()
  vim.uv.hrtime = hrtime
  assert(geometry.measuring(win) and bar().width == 2, "missing first frame")
  assert(lines < count / 4, "first frame walked the file")
end

vim.wo.wrap = true
vim.cmd.edit(fn.fnameescape(path))
local file = api.nvim_get_current_buf()
local marks = {}
for i = 1, 2000 do
  marks[i] = { line = (i - 1) * 10, type = "GitAdd" }
end
require("scrollbar.shared.store").set("gitsigns", file, marks)
first_frame()
complete(file)
-- Reapplying wrap padding must not trigger another pass over the whole file.
assert(lines < count * 1.5, "duplicate full measurement")
assert(bar().hitmap[1][2].type == "GitAdd" and bar().hitmap[1][2].line == 0, "missing or displaced marker")
vim.cmd.redraw()
api.nvim_exec_autocmds("SafeState", {})
scheduler.flush()
lines, blocks = 0, 0
for _ = 1, 50 do
  api.nvim_exec_autocmds("SafeState", {})
end
assert(blocks <= 5, "idle callbacks repeatedly measured the same screen")

-- Switch away mid-measurement. A stale continuation must not measure the
-- replacement buffer or publish geometry from the previous one.
local small = api.nvim_create_buf(true, false)
api.nvim_buf_set_lines(small, 0, -1, false, fn["repeat"]({ "short" }, 75))
local function show(buf)
  api.nvim_win_set_buf(win, buf)
  vim.cmd.redraw()
  scheduler.invalidate_window(win)
  scheduler.flush()
end
show(small)
complete(small)
api.nvim_win_set_buf(win, file)
first_frame()
show(small)
vim.wait(60)
complete(small)
assert(bar().geometry.total_extent == 75)

-- A fold at the end of a short file can move the final line on screen
-- without changing either of the viewport's line numbers.
api.nvim_buf_set_lines(small, 0, -1, false, fn["repeat"]({ "short" }, 12))
vim.wo.foldmethod = "manual"
local function fold_check(expected)
  vim.cmd.redraw()
  api.nvim_exec_autocmds("SafeState", {})
  scheduler.flush()
  assert(bar().geometry.total_extent == expected, "idle throttling hid a fold change")
end
fold_check(12)
vim.cmd("3,8fold")
fold_check(7)
vim.cmd("3foldopen")
fold_check(12)

-- An edit landing between batches has to update both the measured prefix
-- and the rest of the index before the final height is published.
api.nvim_win_set_buf(win, file)
first_frame()
api.nvim_buf_set_lines(file, 0, 2, false, { "short" })
api.nvim_buf_set_lines(file, count - 2, -1, false, { "another", "last" })
api.nvim_exec_autocmds("SafeState", {})
complete(file)
api.nvim_win_text_height = measure
fn.delete(path)
assert(vim.v.errmsg == "", vim.v.errmsg)
print("Bounded first render, final wrapped height, idle probes, buffer switches and mid-load edits verified")
