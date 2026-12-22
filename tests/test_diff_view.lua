-- Run from the dotfiles root: nvim --headless -u NONE -i NONE -n -l tests/test_diff_view.lua
local api, fn = vim.api, vim.fn
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
vim.o.termguicolors = true
vim.o.scrolloff = 0
vim.opt.fillchars:append({ diff = "╱" })
for group, hl in pairs(require("plugins.colorscheme")[1].opts.overrides) do
  api.nvim_set_hl(0, group, hl)
end

local function equal(actual, expected, message)
  assert(
    vim.deep_equal(actual, expected),
    ("%s: expected %s, got %s"):format(message, vim.inspect(expected), vim.inspect(actual))
  )
end

local function settle()
  vim.cmd.redraw()
  api.nvim_exec_autocmds("SafeState", {}) -- -l has no interactive idle loop.
  vim.wait(20)
  vim.cmd.redraw()
end

local function cell(win, line, col)
  local pos = fn.screenpos(win, line, col)
  assert(pos.row > 0, "test cell must be visible")
  return api.nvim__inspect_cell(1, pos.row - 1, pos.col - 1)
end

local function same_row(left, right, old_line, new_line)
  local row = fn.screenpos(left, old_line, 1).row
  assert(row > 0, "old line must be visible")
  equal(fn.screenpos(right, new_line, 1).row, row, "paired screen rows")
end

local original = {
  "header",
  "#include <base.hpp>",
  "keep",
  "#include <obsolete.hpp>",
  "context",
  "def fee(cart, experiments3):",
  "following",
  "price = 100",
}
local updated = {
  "header",
  "#include <added.hpp>",
  "#include <base.hpp>",
  "keep",
  "context",
  "def fee(cart, experiments3, potential_modifiers):",
  "following",
  "price = 200",
}
for i = 1, 50 do
  original[#original + 1] = "context line " .. i
  updated[#updated + 1] = original[#original]
end
local path = fn.tempname()
fn.writefile(updated, path)
local ok, err = xpcall(function()
  vim.cmd.edit(fn.fnameescape(path))
  local ordinary = api.nvim_get_current_win()
  local working = api.nvim_get_current_buf()
  vim.cmd.tabnew()
  local left = api.nvim_get_current_win()
  api.nvim_buf_set_lines(0, 0, -1, false, original)
  vim.bo.buftype, vim.bo.modifiable = "nofile", false
  vim.cmd("rightbelow vnew")
  local right = api.nvim_get_current_win()
  api.nvim_win_set_buf(right, working)
  vim.cmd("windo diffthis | setlocal signcolumn=no foldcolumn=0 nonumber nofoldenable smoothscroll")
  api.nvim_set_hl(0, "TestDiffFunction", { fg = "#99bf83" })
  vim.cmd([[windo syntax match TestDiffFunction /\<fee\>/]])
  vim.wo[left].winhighlight = "Normal:Normal"
  require("config.diff_view").attach(left, right)
  vim.cmd.diffupdate()
  settle()
  -- The first inspection enables highlight metadata for the next redraw.
  api.nvim__inspect_cell(1, 0, 0)
  vim.cmd("redraw!")

  equal(cell(right, 2, 1)[2].background, 0x4f5336, "added include")
  equal(cell(left, 4, 1)[2].background, 0x833a30, "removed include")
  equal(cell(left, 6, 5)[2].background, 0x4f2a27, "original function name")
  equal(cell(left, 6, 5)[2].foreground, 0x99bf83, "function syntax color")
  equal(cell(right, 6, 5)[2].background, 0x3c4132, "updated function name")
  equal(cell(right, 6, updated[6]:find("potential", 1, true))[2].background, 0x505335, "inserted parameter")
  equal(cell(left, 8, 9)[2].background, 0x833a30, "replaced character on the left")
  equal(cell(right, 8, 9)[2].background, 0x505335, "replaced character on the right")
  local function stripe(win, row)
    local col = fn.screenpos(win, 1, 1).col
    local c = api.nvim__inspect_cell(1, row - 1, col - 1)
    equal({ c[1], c[2].foreground, c[2].background }, { "╱", 0x494949, 0x282828 }, "gray filler")
  end
  stripe(left, fn.screenpos(right, 2, 1).row)
  stripe(right, fn.screenpos(left, 4, 1).row)
  stripe(left, fn.screenpos(left, 6, 1).row + 1)
  same_row(left, right, 7, 7)
  equal(vim.wo[left].winhighlight:find("Normal:Normal", 1, true) ~= nil, true, "existing window highlight")

  -- Move the wrap to the original pane by resizing, then move it back with a live edit.
  api.nvim_win_set_width(left, 25)
  settle()
  same_row(left, right, 7, 7)
  local after = { start_row = 6, end_row = 6 }
  equal(api.nvim_win_text_height(right, after).fill, 1, "padding switched sides")
  equal(api.nvim_win_text_height(ordinary, after).fill, 0, "same buffer in a normal window")
  updated[6] = updated[6]:gsub("%):$", ", another_parameter, several_more_parameters, final_parameter):")
  api.nvim_buf_set_lines(working, 5, 6, false, { updated[6] })
  vim.cmd.diffupdate()
  settle()
  same_row(left, right, 7, 7)
  api.nvim_win_call(right, function()
    vim.cmd("silent write")
  end)
  equal(fn.readfile(path), updated, "saving writes source lines only")

  api.nvim_win_set_width(left, 39)
  settle()
  local function keys(s)
    fn.feedkeys(vim.keycode(s), "xt")
    settle()
  end
  local diff = require("config.diff_view")
  local vcs_jumps = {}
  diff.map_hunks()
  diff.map_hunks(working, function(direction)
    vcs_jumps[#vcs_jumps + 1] = { direction, vim.v.count1 }
  end)
  for _, win in ipairs({ left, right }) do
    api.nvim_set_current_win(win)
    for _, motion in ipairs({ "gg]c", "gg2]c", "G[c", "G2[c" }) do
      keys(motion)
      local expected = api.nvim_win_get_cursor(win)
      assert(expected[1] > 1 and expected[1] <= 8, "native motion reached a change")
      keys((motion:gsub("c$", "h")))
      equal(api.nvim_win_get_cursor(win), expected, "diff hunk shortcut for " .. motion)
    end
  end
  equal(vcs_jumps, {}, "both panes navigate the open comparison")
  keys("6Gzt")
  keys("<C-e>")
  assert(api.nvim_win_call(right, fn.winsaveview).skipcol > 0, "new pane starts inside a wrap")
  same_row(left, right, 7, 7)
  keys("<C-w>h<C-y>")
  same_row(left, right, 7, 7)

  vim.cmd("windo setlocal foldenable foldlevel=0")
  settle()
  equal(
    api.nvim_win_call(left, function()
      return fn.foldclosed(30) > 0
    end),
    true,
    "closed context fold"
  )
  local function closed_range()
    return api.nvim_win_call(left, function()
      return { fn.foldclosed(30), fn.foldclosedend(30) }
    end)
  end
  local first, last = unpack(closed_range())
  equal(last, #updated, "trailing context fold")
  keys((first - 1) .. "Gzt")
  local function fold_bar()
    for _, win in ipairs({ left, right }) do
      local text = api.nvim_win_call(win, function() return fn.foldtextresult(first) end)
      equal(vim.trim(text), ("▸ %d lines folded"):format(last-first+1), "fold bar label")
      local pos = fn.screenpos(win, first, 1)
      local rendered = fn.screenstring(pos.row, pos.col + #text:match("^ *"))
      equal(rendered, "▸", "visible fold indicator")
    end
  end
  fold_bar()
  api.nvim_buf_set_lines(working, -2, -1, false, { "changed tail" })
  vim.cmd.diffupdate()
  settle()
  first, last = unpack(closed_range())
  assert(last < #updated, "interior context fold")
  keys((first - 1) .. "Gzt")
  fold_bar()
  equal(fn.screenpos(left,last+1,1).row,fn.screenpos(left,first,1).row+1,"single fold bar")
  keys("30Gzo")
  same_row(left, right, 30, 30)
  equal(api.nvim_win_text_height(left, { start_row = last, end_row = last }).fill, 0, "opening fold removes separator")
  vim.cmd("diffoff!")
  settle()
  equal(vim.wo[left].winhighlight, "Normal:Normal", "original window mappings restored")
  equal(api.nvim_win_text_height(left, after).fill, 0, "leaving diff mode removes padding")
  vim.cmd.tabclose()
  settle()
  keys("2]h")
  vim.cmd.diffthis() -- An ordinary tab can retain 'diff' on its own.
  keys("[h")
  equal(vcs_jumps, { { "next", 2 }, { "prev", 1 } }, "shared working buffer uses VCS hunks outside diff")
  equal(api.nvim_win_text_height(ordinary, after).fill, 0, "closing the diff removes padding")
end, debug.traceback)
fn.delete(path)
assert(ok, err)
print("Diff colors, wrapped rows, scrolling, folds, and editable buffers verified")
