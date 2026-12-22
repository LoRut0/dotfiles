-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_scrollbar.lua
local api, fn = vim.api, vim.fn
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
vim.opt.rtp:append(fn.stdpath("data") .. "/lazy/nvim-scrollbar")
local geometry = require("config.scrollbar.geometry")

-- The thumb has a fixed size, covers both endpoints, and round-trips
-- through every draggable cell. One row of overflow must still scroll.
for _, h in ipairs({ 1, 2, 3, 10, 22, 61 }) do
  for _, n in ipairs({ 1, h, h + 1, 2 * h, 1000, 1000000 }) do
    local first = geometry.handle(n, h, h, 0)
    local size = first.last_row + 1
    assert(first.first_row == 0 and size > 0 and size <= h)
    assert((size == h) == (n <= h or h == 1))
    local top = -1
    for row = 0, h - size do
      local new = geometry.scroll_top(row, h, size, n)
      assert(new > top and new <= math.max(0, n - h))
      local handle = geometry.handle(n, h, h, new)
      assert(handle.first_row == row and handle.last_row == row + size - 1)
      top = new
    end
    if h > 1 then
      assert(top == math.max(0, n - h))
    end
    assert(geometry.handle(n, h, h, n).last_row == h - 1)
  end
end

local plugin = require("plugins.scrollbar")
plugin.config()
local scheduler = require("scrollbar.scheduler")
local renderer = require("scrollbar.renderer")
local w, b = api.nvim_get_current_win(), api.nvim_get_current_buf()
local function settle()
  vim.cmd.redraw()
  vim.wait(40)
  api.nvim_exec_autocmds("SafeState", {})
  vim.wait(40)
  scheduler.flush()
  vim.cmd.redraw()
end
local function check()
  settle()
  local s = assert(renderer.get_state(w))
  local v = fn.winsaveview()
  local top = api.nvim_win_text_height(w, { end_row = v.topline - 1, end_vcol = v.skipcol }).all - v.topfill
  local actual = api.nvim_win_text_height(w, {}).all
  assert(
    s.geometry.total_extent == actual,
    ("expected %d, got %d at %d"):format(actual, s.geometry.total_extent, v.topline)
  )
  assert(s.geometry.viewport_start == top, "wrong viewport")
  assert(s.width == 2, "expected cursor and change columns")
  return s
end

local function mark(s, kind, line)
  local total = s.geometry.total_extent
  local start = api.nvim_win_text_height(w, { end_row = line - 1, end_vcol = 0 }).all
  local offset = start * math.min(1, (s.height - 1) / (total - 1))
  local i = math.floor(offset) + 1
  for col, hit in ipairs(s.hitmap[i]) do
    if hit.type == kind then
      assert(hit.line == line - 1, "wrong target")
      local band = math.floor(offset * 4) % 4 + 1
      local glyph = fn.nr2char(0x2800 + ({ 0x09, 0x12, 0x24, 0xc0 })[band])
      assert(fn.strcharpart(s.rows[i], col - 1, 1) == glyph, "misplaced dots")
      return col
    end
  end
  error(("missing %s at row %d"):format(kind, i))
end

vim.wo.wrap = false
vim.wo.foldmethod = "manual"
api.nvim_buf_set_lines(b, 0, -1, false, fn["repeat"]({ "text" }, 800))
local ns = api.nvim_create_namespace("")
local function add(line, n, above)
  api.nvim_buf_set_extmark(
    b,
    ns,
    line,
    0,
    { virt_lines = fn["repeat"]({ { { "filler" } } }, n), virt_lines_above = above }
  )
end
-- Filler and a closed fold cancel in the total, but change every
-- intervening position. The fold crosses a measurement boundary.
add(0, 130, true)
vim.cmd("205,335fold")
local store = require("scrollbar.shared.store")
store.set("gitsigns", b, { { line = 88, type = "GitChange" }, { line = 799, type = "GitDelete" } })
vim.cmd("normal! 165Gzz")
local state = check()
assert(state.geometry.total_extent == 800)
assert(mark(state, "Cursor", 165) == 2 and mark(state, "GitChange", 89) == 1)
mark(state, "GitDelete", 800)
vim.cmd("normal! 205Gzo")
assert(check().geometry.total_extent == 930)
vim.cmd("normal! zc")
assert(check().geometry.total_extent == 800)
vim.cmd("normal! zE")
api.nvim_buf_clear_namespace(b, ns, 0, -1)
vim.wo.wrap = true
vim.cmd("normal! 10Gzz")
state = check()
assert(mark(state, "Cursor", 10) == 1 and mark(state, "GitChange", 89) == 2)

-- Edits in different blocks can be coalesced before a single redraw.
api.nvim_buf_set_lines(b, 345, 352, false, { ("wrap text "):rep(30) })
api.nvim_buf_set_lines(b, 8, 8, false, { "a", "b", "c" })
api.nvim_buf_set_lines(b, -1, -1, false, { "d" })
vim.cmd("normal! Gzz")
check()
require("scrollbar").hide()
settle()
assert(not renderer.get_state(w))
require("scrollbar").show()
check()
plugin.config()
check()
assert(#api.nvim_get_autocmds({ group = "ReviewScrollbarMouse", event = "WinClosed" }) == 1)

-- Equal-size folds can swap positions without changing total height.
vim.wo.wrap = false
api.nvim_buf_set_lines(b, 0, -1, false, fn["repeat"]({ "text" }, 200))
store.set("gitsigns", b, { { line = 25, type = "GitAdd" } })
vim.cmd("4,10fold")
vim.cmd("25,31fold")
vim.cmd("25foldopen")
vim.cmd("normal! gg")
mark(check(), "GitAdd", 26)
vim.cmd("4foldopen")
vim.cmd("25foldclose")
mark(check(), "GitAdd", 26)
vim.cmd("normal! zE")

-- A viewport of wrapped text should not read the thousands of hidden
-- lines in between. Opening the fold must restore the inline padding.
vim.wo.wrap = true
local wrapped = fn["repeat"]({ "text" }, 10000)
for i = 1, 60 do
  wrapped[i] = ("long text line " .. i .. " "):rep(16)
end
for i = 9940, 9999 do
  wrapped[i] = ("other words " .. i):rep(23)
end
api.nvim_buf_set_lines(b, 0, -1, false, wrapped)
vim.cmd("normal! gg")
check()
local function padded()
  local pads = require("scrollbar.wrap_padding").states[w]
  return #api.nvim_buf_get_extmarks(b, pads.ns, { 1, 0 }, { 1, -1 }, {}) > 0
end
local get_lines, largest = api.nvim_buf_get_lines, 0
api.nvim_buf_get_lines = function(buf, first, last, ...)
  if buf == b then
    largest = math.max(largest, (last == -1 and #wrapped or last) - first)
  end
  return get_lines(buf, first, last, ...)
end
vim.cmd("2,9950fold")
vim.cmd("normal! gg")
check()
assert(not padded())
vim.cmd("2foldopen")
check()
assert(padded())
api.nvim_buf_get_lines = get_lines
assert(largest <= api.nvim_win_get_height(w) + 1, "fold padding read hidden lines")
vim.cmd("normal! zE")

-- Count actual ranges, including implicit start or end rows. A warm
-- cursor move must neither walk all marks nor measure a whole buffer.
local count = 50000
api.nvim_buf_set_lines(b, 0, -1, false, fn["repeat"]({ "foo" }, count))
local changes = {}
for i = 0, 1999 do
  changes[#changes + 1] = { line = 25 * i, type = "GitAdd" }
end
store.set("gitsigns", b, changes)
vim.cmd("normal! 45000Gzz")
check()
local measure, calls, longest = api.nvim_win_text_height, 0, 0
api.nvim_win_text_height = function(win, opts)
  calls = calls + 1
  longest = math.max(longest, (opts.end_row or count - 1) - (opts.start_row or 0) + 1)
  return measure(win, opts)
end
for i = 1, 20 do
  api.nvim_win_set_cursor(w, { 45000 + i, 0 })
  api.nvim_exec_autocmds("CursorMoved", {})
  scheduler.flush()
  api.nvim_exec_autocmds("SafeState", {})
end
api.nvim_win_text_height = measure
assert(calls < 400 and longest < 1000, ("cursor movement made %d height calls, longest %d"):format(calls, longest))
mark(check(), "Cursor", 45020)
print("Scrollbar geometry, folds, filler, mark placement, reload and bounded cursor work verified")
