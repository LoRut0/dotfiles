-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_diff_scrolling.lua
local api, fn = vim.api, vim.fn
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
local diff = require("config.diff_view")

local function settle()
  vim.cmd.redraw()
  vim.wait(1)
  api.nvim_exec_autocmds("SafeState", {})
  vim.cmd.redraw()
  vim.wait(1)
end

local function position(win)
  local v = api.nvim_win_call(win, fn.winsaveview)
  return v.topline, v.skipcol
end

local function exercise(reverse, wrapped, trailing)
  local jump = vim.tbl_contains(vim.opt.scrollopt:get(), "jump")
  vim.cmd.tabnew()
  local left = api.nvim_get_current_win()
  vim.cmd("rightbelow vnew")
  local right = api.nvim_get_current_win()
  for _, win in ipairs({ left, right }) do
    vim.bo[api.nvim_win_get_buf(win)].buftype = "nofile"
  end
  local short, long = reverse and right or left, reverse and left or right
  local base = {}
  for i = 1, 10 do
    base[i] = "context " .. i
  end
  local added = vim.deepcopy(base)
  for i = 1, 200 do
    added[#added + 1] = "insertion " .. i .. (wrapped and string.rep(" word", 16) or "")
  end
  if not trailing then
    for i = 1, 40 do
      base[#base + 1] = "following " .. i
      added[#added + 1] = base[#base]
    end
  end
  api.nvim_buf_set_lines(api.nvim_win_get_buf(short), 0, -1, false, base)
  api.nvim_buf_set_lines(api.nvim_win_get_buf(long), 0, -1, false, added)
  vim.cmd("windo diffthis | setlocal nofoldenable smoothscroll scrolloff=0")
  vim.cmd.diffupdate()
  diff.attach(left, right)
  assert(not vim.tbl_contains(vim.opt.scrollopt:get(), "jump"))
  api.nvim_set_current_win(long)
  settle()
  for _, key in ipairs({ "<C-e>", "<C-y>" }) do
    local down = key == "<C-e>"
    for _ = 1, down and 100 or 20 do
      local row, skip = position(long)
      fn.feedkeys(vim.keycode(key), "xt")
      settle()
      local nextrow, nextskip = position(long)
      local step = (nextrow - row) * (down and 1 or -1)
      assert(
        step == 1 or (step == 0 and (nextskip - skip) * (down and 1 or -1) > 0),
        ("scroll %s moved from %d:%d to %d:%d"):format(key, row, skip, nextrow, nextskip)
      )
    end
    local row, skip = position(long)
    assert(row > 10 and row < 210, "inside the insertion")
    api.nvim_set_current_win(short)
    settle()
    local after, afterskip = position(long)
    assert(after == row and afterskip == skip, ("focus moved the other pane from %d to %d"):format(row, after))
    -- Drive the next scroll from the pane full of filler, then switch back.
    if not down then
      api.nvim_set_current_win(long)
      settle()
      assert(position(long) == row)
    end
  end
  api.nvim_win_close(right, true)
  api.nvim_win_close(left, true)
  assert(vim.tbl_contains(vim.opt.scrollopt:get(), "jump") == jump)
end

exercise(false, false, false)
exercise(true, true, false)
exercise(false, true, true)
print("Scrolling and focus stay stable inside large one-sided hunks")
