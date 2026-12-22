-- Run from dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_diff_mouse.lua
-- Send real mouse input to a second Neovim so its input loop processes scrollbind.
local fn = vim.fn
local child = fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true })
local function rpc(method, ...)
  return vim.rpcrequest(child, method, ...)
end

local ok, err = xpcall(function()
  local panes = rpc(
    "nvim_exec_lua",
    [[
    local api = vim.api
    vim.opt.rtp:prepend(vim.fn.getcwd() .. "/home/.config/nvim")
    vim.o.mouse = "a"
    local left = api.nvim_get_current_win()
    vim.cmd("rightbelow vnew")
    local right = api.nvim_get_current_win()
    local lines = {}
    for i = 1, 100 do lines[i] = "line " .. i end
    api.nvim_buf_set_lines(api.nvim_win_get_buf(left), 0, -1, false, lines)
    lines[80] = "changed"
    api.nvim_buf_set_lines(api.nvim_win_get_buf(right), 0, -1, false, lines)
    vim.cmd("windo diffthis | setlocal nofoldenable scrolloff=0")
    vim.cmd.diffupdate()
    require("config.diff_view").attach(left, right)
    return { left, right }
  ]],
    {}
  )
  for _, focused in ipairs(panes) do
    rpc("nvim_set_current_win", focused)
    for _, hovered in ipairs(panes) do
      local pos = rpc("nvim_win_get_position", hovered)
      for _, step in ipairs({ 1, 3 }) do
        rpc("nvim_set_option_value", "mousescroll", ("ver:%d,hor:6"):format(step), {})
        for _, direction in ipairs({ "down", "up" }) do
          rpc("nvim_input_mouse", "wheel", direction, "", 0, pos[1] + 3, pos[2] + 5)
          local expected = direction == "down" and 1 + step or 1
          assert(
            vim.wait(1000, function()
              local rows = rpc(
                "nvim_exec_lua",
                [[
              local left, right = ...
              return { vim.fn.getwininfo(left)[1].topline, vim.fn.getwininfo(right)[1].topline }
            ]],
                panes
              )
              return rows[1] == expected and rows[2] == expected
            end, 5),
            ("wheel %s over %d with focus on %d should move both panes to %d"):format(
              direction,
              hovered,
              focused,
              expected
            )
          )
          assert(rpc("nvim_get_current_win") == focused, "scrolling changed keyboard focus")
        end
      end
    end
  end
  -- Keep focus on the shorter buffer. A scroll margin and wrapped insertion
  -- used to make the view jump backwards when crossing either hunk boundary.
  rpc(
    "nvim_exec_lua",
    [[
    local left, right = ...
    local api = vim.api
    local a, b = {}, {}
    for i = 1, 100 do
      if i == 41 then
        for j = 1, 64 do b[#b + 1] = ("added %d "):format(j) .. ("word "):rep(j % 20) end
      end
      a[i] = "shared " .. i
      b[#b + 1] = a[i]
    end
    api.nvim_buf_set_lines(api.nvim_win_get_buf(left), 0, -1, false, a)
    api.nvim_buf_set_lines(api.nvim_win_get_buf(right), 0, -1, false, b)
    vim.cmd("windo setlocal scrolloff=4 smoothscroll")
    vim.cmd.diffupdate()
    vim.o.mousescroll = "ver:1,hor:6"
    api.nvim_set_current_win(left)
    function wheel_state()
      local v = api.nvim_win_call(right, vim.fn.winsaveview)
      local marker
      for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local config = api.nvim_win_get_config(win)
        if config.relative == "win" and config.win == left and config.mouse == false then
          local label = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1]
          marker = tonumber(label:match("%+(%d+)"))
        end
      end
      return { v.topline, v.skipcol, marker or 0, vim.fn.screenpos(left, 41, 1).row, vim.fn.screenpos(right, 105, 1).row }
    end
  ]],
    panes
  )
  local function state()
    return rpc("nvim_exec_lua", "return wheel_state()", {})
  end
  local current = state()
  for _, direction in ipairs({ "down", "up" }) do
    local down = direction == "down"
    local pos = rpc("nvim_win_get_position", panes[down and 2 or 1])
    local saw_gap = false
    for _ = 1, 300 do
      rpc("nvim_input_mouse", "wheel", direction, "", 0, pos[1] + 3, pos[2] + 5)
      local previous = current
      assert(
        vim.wait(500, function()
          current = state()
          return current[1] ~= previous[1] or current[2] ~= previous[2]
        end, 2),
        "wheel stopped moving inside the diff"
      )
      local delta = current[1] - previous[1]
      local movement = delta == 0 and current[2] - previous[2] or delta
      assert(math.abs(delta) <= 1 and (down and movement > 0 or not down and movement < 0), "wheel jumped")
      if current[3] ~= 0 then
        assert(current[3] == current[1], "filler does not follow the visible working-copy line")
        if not saw_gap then
          for i, key in ipairs({ "<C-w>l", "<C-w>h" }) do
            rpc("nvim_input", key)
            assert(vim.wait(500, function()
              return rpc("nvim_get_current_win") == panes[3 - i]
            end, 2))
            local switched = state()
            assert(switched[1] == current[1] and switched[2] == current[2], "switching panes jumped inside the gap")
          end
        end
        saw_gap = true
      else
        assert(current[4] == current[5], "shared code at the gap boundary drifted apart")
      end
      if down and current[1] >= 135 or not down and current[1] == 1 then
        break
      end
    end
    assert(saw_gap and current[1] == (down and 135 or 1), "could not cross the complete insertion")
    assert(rpc("nvim_get_current_win") == panes[1])
    assert(rpc("nvim_get_option_value", "scrollbind", { win = panes[1] }))
    assert(rpc("nvim_get_option_value", "scrolloff", { win = panes[1] }) == 4)
  end

  rpc("nvim_ui_attach", 114, 34, { rgb = true })
  rpc(
    "nvim_exec_lua",
    [[
    local left, right = ...
    local api, fn = vim.api, vim.fn
    local a, b = {}, {}
    for i = 1, 200 do
      a[i] = ("line %03d context"):format(i)
      b[#b + 1] = (i == 5 or (i >= 116 and i <= 132) or i == 198) and ("replacement " .. i) or a[i]
      if i == 5 then vim.list_extend(b, { "insert a", "insert b" }) end
    end
    a[108] = ("nearby wrapped common line "):rep(21)
    b[110] = a[108]
    a[118], b[120] = ("left wrap "):rep(13), ("right wrap "):rep(13)
    api.nvim_buf_set_lines(api.nvim_win_get_buf(left), 0, -1, false, a)
    api.nvim_buf_set_lines(api.nvim_win_get_buf(right), 0, -1, false, b)
    vim.o.mousetime = 0
    vim.o.diffopt = "internal,filler,context:4"
    api.nvim_win_set_width(left, 36)
    vim.cmd("windo setlocal foldenable foldcolumn=1 number")
    vim.cmd.diffupdate()

    function fold_click_state(probe)
      local result = { focus = api.nvim_get_current_win(), cursors = {}, folds = {}, bars = {} }
      for i, win in ipairs({ left, right }) do
        local cursor = api.nvim_win_get_cursor(win)
        local pos = fn.screenpos(win, cursor[1], cursor[2] + 1)
        result.cursors[i] = { cursor[1], cursor[2], pos.row, pos.col }
        local first = api.nvim_win_call(win, function() return fn.foldclosed(probe) end)
        result.folds[i] = first
        result.bars[i] = first > 0 and fn.screenpos(win, first, 1).row or 0
      end
      return result
    end
  ]],
    panes
  )
  local function click(row, col)
    for _, action in ipairs({ "press", "release" }) do
      rpc("nvim_input_mouse", "left", action, "", 0, row - 1, col - 1)
    end
  end
  local function fold_state(probe)
    return rpc("nvim_exec_lua", "return fold_click_state(...)", { probe })
  end
  for _, case in ipairs({
    { focus = 1, hover = 1, probe = 50 },
    { focus = 2, hover = 1, probe = 50, gutter = true },
    { focus = 1, hover = 2, probe = 155 },
  }) do
    local focused, hovered = panes[case.focus], panes[case.hover]
    local line = (case.probe == 50 and 118 or 130) + 2 * (case.focus - 1)
    rpc(
      "nvim_exec_lua",
      [[
      local win, line, col = ...
      vim.cmd("windo normal! zM")
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { line, col })
      vim.cmd("normal! zz")
      vim.cmd.normal({ bang = true, args = { "3" .. vim.keycode("<C-e>") } })
    ]],
      { focused, line, case.probe == 50 and 71 or 7 }
    )
    vim.wait(40)
    local before = fold_state(case.probe)
    assert(before.folds[1] > 0 and before.folds[2] == before.folds[1] + 2)
    assert(before.bars[case.hover] > 0, "fold bar must be on screen")
    local col = rpc("nvim_win_get_position", hovered)[2] + (case.gutter and 1 or 21)
    click(before.bars[case.hover], col)
    assert(
      vim.wait(500, function()
        return vim.deep_equal(fold_state(case.probe).folds, { -1, -1 })
      end, 5),
      "click must open the corresponding fold in both revisions"
    )
    vim.wait(40) -- Allow native scrollbind to process the new top lines.
    local after = fold_state(case.probe)
    assert(after.focus == focused, "opening a fold changed keyboard focus")
    assert(vim.deep_equal(after.cursors, before.cursors), "opening a fold moved a cursor or its screen position")
    assert(fold_state(case.probe == 50 and 155 or 50).folds[1] > 0, "an unrelated fold opened")
  end
  local code = rpc("nvim_exec_lua", "return vim.fn.screenpos(...)", { panes[2], 133, 3 })
  assert(code.row > 0)
  click(code.row, code.col)
  assert(
    vim.wait(500, function()
      return rpc("nvim_get_current_win") == panes[2] and rpc("nvim_win_get_cursor", panes[2])[1] == 133
    end, 5),
    "clicking ordinary diff text should still place the cursor"
  )
end, debug.traceback)
fn.jobstop(child)
assert(ok, err)
print("Wheel scrolling and clicking fold bars keep both diff panes aligned")
