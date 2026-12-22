-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_diff_scrollbar.lua
local api, fn = vim.api, vim.fn
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
vim.opt.rtp:append(fn.stdpath("data") .. "/lazy/nvim-scrollbar")
require("plugins.scrollbar").config()

vim.o.diffopt = "internal,filler,context:3"
local base, working = {}, {}
for line = 1, 356 do
  base[line] = "context " .. line
  working[line] = base[line]
end
local changed = { 6, 220 }
for line = 191, 200 do
  changed[#changed + 1] = line
end
for _, line in ipairs(changed) do
  working[line] = "new " .. line
end
working[220] = ("wrapped "):rep(30)

local left = api.nvim_get_current_win()
local old = api.nvim_get_current_buf()
api.nvim_buf_set_lines(old, 0, -1, false, base)
vim.cmd("rightbelow vnew")
local right = api.nvim_get_current_win()
local new = api.nvim_get_current_buf()
api.nvim_buf_set_lines(new, 0, -1, false, working)
require("config.diff_view").set_buffers(left, right, { old, new })
vim.cmd.diffupdate()

local function settle()
  vim.cmd.redraw()
  vim.wait(40)
  api.nvim_exec_autocmds("SafeState", {}) -- -l has no interactive idle loop.
  vim.wait(40)
  require("scrollbar.scheduler").flush()
  vim.cmd.redraw()
end

local dots = { 0x09, 0x12, 0x24, 0xc0 }
local function verify(win, kind)
  local state = assert(require("scrollbar.renderer").get_state(win))
  local total = api.nvim_win_text_height(win, {}).all
  assert(state.geometry.total_extent == total, "scrollbar kept the previous folded height")
  local scale = total <= state.height and 1 or (state.height - 1) / (total - 1)
  local ranges = {}
  for _, line in ipairs(changed) do
    local start = api.nvim_win_text_height(win, { end_row = line - 1, end_vcol = 0 }).all
    local finish = api.nvim_win_text_height(win, { end_row = line - 1 }).all
    ranges[line - 1] = { start * scale, finish * scale }
  end
  local drawn = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(state.float_buf, -1, 0, -1, { details = true })) do
    if mark[4].virt_text then
      drawn[mark[2] + 1] = table.concat(vim.tbl_map(function(chunk)
        return chunk[1]
      end, mark[4].virt_text))
    end
  end
  local layout = state.config.layout
  local column = layout.lanes[layout.catchall_lane].first_column
  for i = 1, state.height do
    local hit = state.hitmap[i][column]
    local mask = 0
    for band = 1, 4 do
      local start = i - 1 + (band - 1) / 4
      for _, range in pairs(ranges) do
        if range[1] < start + 0.25 and start < range[2] then
          mask = bit.bor(mask, dots[band])
        end
      end
    end
    if mask == 0 then
      assert(hit.type ~= kind, ("unexpected %s on row %d"):format(kind, i))
    else
      local glyph = mask == 255 and "┃" or fn.nr2char(0x2800 + mask)
      local actual = fn.strcharpart(drawn[i], column - 1, 1)
      assert(actual == glyph, ("%s on row %d should be %s, got %s"):format(kind, i, glyph, actual))
      local target = ranges[hit.line]
      assert(hit.type == kind and target and target[1] < i and i - 1 < target[2], "click must target this change")
    end
  end
  return total
end

local function check()
  settle()
  verify(left, "ReviewRemoved")
  return verify(right, "ReviewAdded")
end

local folded = check()
assert(fn.foldclosedend(100) > 160 and fn.foldclosedend(300) == #working)
assert(api.nvim_win_text_height(right, { start_row = 219, end_row = 219 }).all > 2)
vim.cmd("normal! 100Gzo")
local opened = check()
assert(opened > folded + 150)
vim.cmd("normal! zc")
assert(check() == folded)
vim.cmd("normal! zR")
assert(check() > opened)
vim.cmd("normal! zM")
assert(check() == folded)
vim.cmd("vertical resize 27")
check()

require("config.diff_view").detach(right)
vim.cmd("windo diffthis")
vim.cmd.diffupdate()
local native = check()
vim.cmd("normal! 100Gzo")
assert(check() > native + 150)
vim.cmd("normal! zc")
assert(check() == native)
for _, win in ipairs({ left, right }) do
  api.nvim_win_call(win, function()
    vim.wo.foldmethod = "manual"
    vim.cmd("normal! zE")
    vim.cmd("2,218fold")
    vim.cmd("222,356fold")
  end)
end
assert(check() < api.nvim_win_get_height(right))
api.nvim_buf_set_lines(new, #working - 1, -1, false, { "changed at EOF" })
changed[#changed + 1] = #working
vim.cmd("windo setlocal foldmethod=diff")
vim.cmd.diffupdate()
vim.cmd("normal! zR")
check()

-- Neovim can restore 'diff' when a reviewed file is reopened in an ordinary tab.
vim.cmd.tabnew()
local editor, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
local lines = fn["repeat"]({ "context" }, 2998)
api.nvim_buf_set_lines(buf, 0, -1, false, lines)
vim.cmd.diffthis()
local store = require("scrollbar.shared.store")
assert(store.set("mini_diff", buf, { { line = 1265, type = "MiniDiffChange" } }))
assert(store.set("gitsigns", buf, { { line = 2100, type = "GitAdd" } }))

local function mark_rows(win)
  local rows = {}
  for _, row in ipairs(assert(require("scrollbar.renderer").get_state(win)).hitmap) do
    for _, hit in ipairs(row) do
      if hit.type then
        rows[hit.type] = hit.line
      end
    end
  end
  return rows
end
local function check_working_marks()
  settle()
  local rows = mark_rows(editor)
  assert(rows.MiniDiffChange == 1265 and rows.GitAdd == 2100, "a standalone window lost its working-copy marks")
  assert(not rows.ReviewAdded and not rows.ReviewRemoved)
end
for _, wrap in ipairs({ true, false }) do
  vim.wo[editor].wrap = wrap
  check_working_marks()
end

vim.cmd("rightbelow vnew")
local peer = api.nvim_get_current_win()
lines[#lines + 1] = "peer only"
api.nvim_buf_set_lines(0, 0, -1, false, lines)
vim.cmd.diffthis()
vim.cmd.diffupdate()
settle()
local paired = mark_rows(editor)
assert(not paired.MiniDiffChange and not paired.GitAdd, "a one-sided diff mixed working-copy and review marks")
assert(mark_rows(peer).ReviewAdded == #lines - 1)
vim.cmd.close({ bang = true })
assert(vim.wo[editor].diff)
vim.cmd("normal! zR") -- Show the two working-copy changes in separate scrollbar cells.
check_working_marks()
print("Diff scrollbar ranges and working-copy marks verified in paired and standalone windows")

-- :wincmd x sends WinEnter only to one side. Both mark sets depend on
-- window order. A third diff pane suspends the two-way comparison.
vim.cmd.tabnew()
local first = api.nvim_get_current_win()
local original = fn["repeat"]({ "same" }, 100)
original[48] = "Upper"
api.nvim_buf_set_lines(0, 0, -1, false, original)
vim.cmd("rightbelow vnew")
local second = api.nvim_get_current_win()
original[48] = "upper"
api.nvim_buf_set_lines(0, 0, -1, false, original)
vim.cmd("windo diffthis | setlocal nofoldenable")
vim.cmd.diffupdate()
local function directions(before, after)
  settle()
  local a, b = mark_rows(before), mark_rows(after)
  assert(a.ReviewRemoved == 47 and not a.ReviewAdded)
  assert(b.ReviewAdded == 47 and not b.ReviewRemoved)
end

directions(first, second)
vim.cmd("wincmd x")
directions(second, first)
vim.cmd("wincmd x")
directions(first, second)
vim.cmd("rightbelow vnew")
vim.cmd.diffthis()
settle()
assert(not mark_rows(first).ReviewRemoved and not mark_rows(second).ReviewAdded)
vim.cmd.close({ bang = true })
directions(first, second)
vim.opt.diffopt:append("icase")
settle()
assert(not mark_rows(first).ReviewRemoved and not mark_rows(second).ReviewAdded)
vim.opt.diffopt:remove("icase")
vim.cmd.tabnew() -- the scheduled diff refresh still belongs to the previous tab
settle()
vim.cmd.tabclose()
directions(first, second)
print("Native split order, third pane, tab changes and diff options verified")
