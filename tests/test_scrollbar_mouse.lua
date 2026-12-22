-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_scrollbar_mouse.lua
-- With SCROLLBAR_FULL=1 the child also loads the rest of the profile.
local fn = vim.fn
local cmd = { vim.v.progpath, "--embed", "--headless", "-i", "NONE", "-n" }
if not vim.env.SCROLLBAR_FULL then
  vim.list_extend(cmd, { "-u", "NONE" })
end
local child = fn.jobstart(cmd, { rpc = true })
local function run(code, ...)
  return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
end

local function wait_for(condition, message)
  assert(
    vim.wait(2000, function()
      return run("return " .. condition) == true
    end, 10),
    message
  )
end

local function mouse(action, row, col)
  -- An embedded, headless split can report the old grid width until the
  -- redraw that positions the NE-anchored float has completed.
  local pos
  assert(
    vim.wait(1000, function()
      pos = run([[
      vim.cmd.redraw({ bang = true })
      if not bar() then return end
      local p = fn.win_screenpos(bar().float_win)
      local info = fn.getwininfo(w)[1]
      local col = info.wincol + (vim.wo[w].wrap and info.width - bar().width or 0)
      if p[2] == col and col + bar().width - 1 <= vim.o.columns then return p end
    ]])
      return type(pos) == "table"
    end, 10),
    "scrollbar outside the grid"
  )
  vim.rpcrequest(child, "nvim_input_mouse", "left", action, "", 0, pos[1] - 1 + row, pos[2] - 1 + (col or 1))
  if action == "press" then
    wait_for("api.nvim_get_current_win() == bar().float_win", "press did not focus the scrollbar")
  elseif action == "release" then
    wait_for(
      "api.nvim_get_current_win() == w and not bar().handle_pressed",
      "release left focus or highlighting behind"
    )
  end
end

local function drag(row)
  mouse("drag", row)
  wait_for("bar().handle_pressed and bar().handle.last_row == bar().height - 1", "thumb missed the bottom")
  wait_for("at_end() and mark_follows_cursor()", "viewport or cursor mark missed the bottom")
end

local ok, err = xpcall(function()
  run([[
    api, fn = vim.api, vim.fn
    if not vim.env.SCROLLBAR_FULL then
      vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
      vim.opt.rtp:append(fn.stdpath("data") .. "/lazy/nvim-scrollbar")
      require("plugins.scrollbar").config()
    else
      vim.cmd("enew!")
    end
    vim.o.mouse = "a"
    vim.o.scrolloff = 4
    vim.wo.foldmethod = "manual"
    vim.wo.wrap = true
    vim.wo.smoothscroll = true
    w, b = api.nvim_get_current_win(), api.nvim_get_current_buf()
    lines = {}
    for i = 1, 200 do lines[i] = "line " .. i end
    api.nvim_buf_set_lines(b, 0, -1, false, lines)
    function bar(win) return require("scrollbar.renderer").get_state(win or w) end
    function top(win) return bar(win).geometry.viewport_start end
    function at_end()
      local t = api.nvim_win_text_height(w, {}).all
      return bar().geometry.total_extent == t and top() == t - bar().height and fn.getwininfo(w)[1].botline == api.nvim_buf_line_count(api.nvim_win_get_buf(w))
    end
    function mark(kind)
      for i, row in ipairs(bar().hitmap) do
        for col, cell in ipairs(row) do
          if cell.type == kind then return { i - 1, col - 1, cell.line + 1 } end
        end
      end
    end
    function mark_follows_cursor()
      local cursor = mark("Cursor")
      return cursor and cursor[3] == api.nvim_win_get_cursor(w)[1] and cursor[1] >= bar().handle.first_row and cursor[1] <= bar().handle.last_row
    end
  ]])
  wait_for("bar() and bar().geometry.total_extent == 200", "scrollbar missing")
  local bottom = run("return bar().height - 1")
  mouse("press", 1)
  drag(bottom)
  mouse("drag", 1)
  wait_for("top() == 0 and api.nvim_win_get_cursor(w)[1] == 1", "dragging back did not restore the initial view")
  mouse("release", 1)

  mouse("press", bottom)
  mouse("release", bottom)
  wait_for("at_end()", "track click overscrolled EOF")
  mouse("press", 0)
  mouse("release", 0)
  wait_for("top() == 0", "track click missed the first row")

  -- Check a keyboard jump too. Reusing the previous bottom line would
  -- ask the padding provider to read every line from here to EOF.
  vim.rpcrequest(child, "nvim_input", "G")
  wait_for("fn.line('.') == 200 and at_end()", "keyboard jump missed the last page")
  vim.rpcrequest(child, "nvim_input", "gg")
  wait_for("fn.line('.') == 1 and top() == 0", "keyboard jump missed the first page")
  assert(run('return require("scrollbar.wrap_padding").states[w].last <= bar().height + 1'), "stale padding bounds")

  run([[
    vim.cmd("60,180fold")
    vim.cmd("normal! gg")
  ]])
  wait_for("bar().geometry.total_extent == 80", "folded extent stayed stale")
  mouse("press", 1)
  mouse("drag", 15)
  wait_for("top() > 0", "thumb failed to move")
  drag(bottom)
  mouse("release", bottom)
  assert(run("return fn.foldclosed(120) == 60"), "drag opened a closed fold")
  run('require("scrollbar.shared.store").set("gitsigns", b, {{ line = 119, type = "GitChange" }})')
  wait_for('mark("GitChange") ~= nil', "missing working-copy mark")
  local hit = run('return mark("GitChange")')
  mouse("press", hit[1], hit[2])
  mouse("release", hit[1], hit[2])
  wait_for("fn.line('.') == 120 and fn.foldclosed(120) == -1", "mark click did not reveal its real line")

  run([[
    vim.cmd("normal! zE")
    api.nvim_buf_set_lines(b, 0, -1, false, {"first", "second", "third"})
    vim.cmd("normal! 2G")
  ]])
  wait_for("bar().geometry.total_extent == 3", "short file was not remeasured")
  mouse("press", 1)
  mouse("drag", bottom)
  mouse("release", bottom)
  assert(run("return fn.line('.') == 2 and top() == 0"), "drag moved a full-height handle")

  run([[
    api.nvim_buf_set_lines(b, 0, -1, false, { ("word "):rep(3900) })
    vim.cmd("normal! gg0")
  ]])
  wait_for("bar().geometry.total_extent > 200", "wrapped line not measured")
  mouse("press", 1)
  drag(bottom)
  mouse("release", bottom)
  assert(run("return fn.winsaveview().skipcol > 0"), "could not scroll within a wrapped line")

  -- Keep the first frame visible until the actual mouse event requests
  -- the precise wrapped extent. A line-based drag would stop far too early.
  run([[
    local Index = require("config.scrollbar.index")
    local advance = Index.advance
    Index.advance = function(self, immediate)
      if not immediate then return false end
      Index.advance = advance
      return advance(self, true)
    end
    opening = api.nvim_create_buf(true, false)
    api.nvim_buf_set_lines(opening, 0, -1, false, fn["repeat"]({("word "):rep(48)}, 1400))
    api.nvim_win_set_buf(w, opening)
    vim.wo.wrap = true
    vim.wo.smoothscroll = true
    vim.cmd("normal! gg0")
  ]])
  wait_for(
    'bar() and bar().source_buf == opening and require("config.scrollbar.geometry").measuring(w)',
    "missing first frame"
  )
  mouse("press", 1)
  drag(bottom)
  mouse("release", bottom)
  wait_for('at_end() and not require("config.scrollbar.geometry").measuring(w)', "early drag missed the last page")

  run([[
    api.nvim_win_set_buf(w, b)
    api.nvim_buf_delete(opening, {force = true})
    api.nvim_buf_set_lines(b, 0, -1, false, lines)
    vim.cmd("normal! gg0")
  ]])
  wait_for("bar() and bar().geometry.total_extent == 200 and top() == 0", "restoring ordinary buffer failed")
  mouse("press", 1)
  run('api.nvim_buf_set_lines(b, 10, 11, false, { "edited during drag" })')
  mouse("drag", bottom)
  mouse("release", bottom)
  assert(run("return top() == 0 and fn.line('.') == 1"), "stale drag moved the source")

  -- The winbar takes one row from the text area. A press on the old
  -- track must not scroll the resized window.
  mouse("press", 1)
  run('vim.wo[w].winbar = "Scrollbar check"')
  wait_for("bar().height == " .. bottom, "winbar did not resize the track")
  mouse("drag", bottom - 1)
  mouse("release", bottom - 1)
  assert(run("return top() == 0 and fn.line('.') == 1"), "resize moved the viewport")
  mouse("press", 1)
  drag(bottom - 1)
  mouse("release", bottom - 1)
  run('vim.wo.winbar = "" vim.cmd("normal! gg")')
  wait_for("bar().height == " .. (bottom + 1) .. " and top() == 0", "track failed to restore after winbar")

  run([[
    left, old = w, b
    vim.o.diffopt = "internal,filler,context:3"
    vim.cmd("rightbelow vnew")
    w, b = api.nvim_get_current_win(), api.nvim_get_current_buf()
    for i = 1, 350 do table.insert(lines, 30, "added " .. i) end
    api.nvim_buf_set_lines(b, 0, -1, false, lines)
    require("config.diff_view").set_buffers(left, w, { old, b })
    vim.cmd("windo setlocal nofoldenable smoothscroll")
    vim.cmd.diffupdate()
  ]])
  wait_for("bar() and bar(left) and bar().geometry.total_extent == 550 and top() == 0", "review not ready")
  mouse("press", 1)
  mouse("drag", 11)
  wait_for("top() > 200 and top() < 350 and top(left) == top()", "peer lagged inside the insertion")
  drag(bottom)
  wait_for("top(left) == top() and vim.wo[left].scrollbind", "peer failed to rebind")
  mouse("release", bottom)
  wait_for("top(left) == top() and at_end()", "diff jumped after release")
  -- Try the scrollbar on the shorter side of a native diff. Neovim
  -- normally scrolls its peer back to line 30 when this side gains focus.
  run([[
    require("config.diff_view").detach(w)
    right, working = w, b
    w, b = left, old
    vim.cmd("windo diffthis | setlocal nofoldenable")
    vim.cmd.diffupdate()
    vim.cmd("windo normal! gg0")
    vim.cmd("redraw!")
  ]])
  wait_for("bar() and bar(right) and bar().geometry.total_extent == 550 and top() == 0", "native diff not ready")
  mouse("press", 1)
  mouse("drag", 11)
  wait_for("top() > 200 and top() < 350 and top(right) == top()", "native thumbs diverged over filler")
  local gap = run("return top(right)")
  mouse("release", 11)
  wait_for(
    "top() == " .. gap .. " and top(right) == top() and fn.getwininfo(right)[1].topline == top() + 1",
    "returning to a native filler pane moved the comparison"
  )

  -- Reuse the same windows with a leading insertion and a trailing one.
  for _, at in ipairs({ 1, 201 }) do
    run(
      [[
      local at = ...
      local text = api.nvim_buf_get_lines(b, 0, -1, false)
      for i = 1, 350 do table.insert(text, at, "extra " .. i) end
      api.nvim_buf_set_lines(working, 0, -1, false, text)
      require("config.diff_view").set_buffers(w, right, { b, working })
      vim.cmd("windo setlocal nofoldenable")
      vim.cmd.diffupdate()
      api.nvim_set_current_win(right)
      vim.cmd("normal! gg0")
      vim.cmd("redraw!")
    ]],
      at
    )
    wait_for(
      "bar() and bar(right) and bar().geometry.total_extent == 550 and top() == 0 and top(right) == 0",
      "leading change misaligned the initial thumbs"
    )
    mouse("press", 1, 0)
    mouse("drag", bottom, 0)
    wait_for("top() == 550 - bar().height and top(right) == top()", "missing last page of one-sided diff")
    mouse("release", bottom, 0)
    wait_for("top() == 550 - bar().height and top(right) == top()", "jumped out of one-sided diff on release")
  end
  assert(run("return vim.v.errmsg") == "", run("return vim.v.errmsg"))
end, debug.traceback)
vim.rpcnotify(child, "nvim_command", "qa!")
fn.jobwait({ child }, 1500)
assert(ok, err)
print("Mouse drag, track and marker clicks, focus, cancellation, wrapped lines and two-pane alignment verified")
