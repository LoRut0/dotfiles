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
end, debug.traceback)
fn.jobstop(child)
assert(ok, err)
print("Wheel scrolling over either diff pane keeps both panes aligned")
