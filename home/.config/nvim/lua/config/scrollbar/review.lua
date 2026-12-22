local api, fn = vim.api, vim.fn
local M = {}

-- A restored 'diff' flag without a second revision is an ordinary editor.
-- Managed reviews keep their direction even if the user rearranges the panes.
function M.pair(win)
  if not vim.wo[win].diff then
    return
  end
  local left, right = require("config.diff_view").pair(win)
  if left and vim.wo[left].diff and vim.wo[right].diff then
    return left, right
  end
  local panes = {}
  local function collect(node)
    if node[1] == "leaf" then
      if vim.wo[node[2]].diff then
        panes[#panes + 1] = node[2]
      end
    else
      for _, child in ipairs(node[2]) do
        collect(child)
      end
    end
  end
  collect(fn.winlayout(api.nvim_tabpage_get_number(api.nvim_win_get_tabpage(win))))
  if
    #panes == 2
    and (win == panes[1] or win == panes[2])
    and api.nvim_win_get_buf(panes[1]) ~= api.nvim_win_get_buf(panes[2])
  then
    return panes[1], panes[2]
  end
end

local function bound_peer(win)
  if not vim.wo[win].scrollbind then
    return
  end
  local left, right = M.pair(win)
  local peer = win == left and right or left
  if peer and vim.wo[peer].scrollbind then
    return peer
  end
end

local function contents(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  if #lines == 1 and lines[1] == "" then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

local flags = {
  iwhite = "ignore_whitespace_change",
  iwhiteall = "ignore_whitespace",
  iwhiteeol = "ignore_whitespace_change_at_eol",
  iblank = "ignore_blank_lines",
  ["indent-heuristic"] = "indent_heuristic",
}

local function compare(a, b)
  local opts = { result_type = "indices" }
  local before, after = contents(a), contents(b)
  for _, opt in ipairs(vim.opt.diffopt:get()) do
    if flags[opt] then
      opts[flags[opt]] = true
    end
    if opt == "icase" then
      before, after = fn.tolower(before), fn.tolower(after)
    end
    opts.algorithm = opt:match("^algorithm:(.+)") or opts.algorithm
    opts.linematch = tonumber(opt:match("^linematch:(%d+)")) or opts.linematch
  end
  local old, new = {}, {}
  local diff = (vim.text and vim.text.diff) or vim.diff
  for _, h in ipairs(diff(before, after, opts)) do
    for line = h[1], h[1] + h[2] - 1 do
      old[#old + 1] = { line = line - 1, type = "ReviewRemoved" }
    end
    for line = h[3], h[3] + h[4] - 1 do
      new[#new + 1] = { line = line - 1, type = "ReviewAdded" }
    end
  end
  return old, new
end

function M.register()
  local providers = require("scrollbar.providers")
  local scheduler = require("scrollbar.scheduler")
  local cache, refresh = {}, nil
  local function changes(win)
    local left, right = M.pair(win)
    if not left then
      return {}
    end
    local tab = api.nvim_win_get_tabpage(win)
    local a, b = api.nvim_win_get_buf(left), api.nvim_win_get_buf(right)
    local key = { a, b, api.nvim_buf_get_changedtick(a), api.nvim_buf_get_changedtick(b), vim.o.diffopt }
    local entry = cache[tab]
    -- :wincmd x only refreshes the window gaining focus. Refresh both
    -- directions when native splits trade places.
    if entry and (entry.left ~= left or entry.right ~= right) and refresh then
      refresh(tab)
    end
    if not entry or not vim.deep_equal(key, entry.key) then
      local old, new = compare(a, b)
      entry = { key = key, old = old, new = new }
      cache[tab] = entry
    end
    entry.left, entry.right = left, right
    return win == left and entry.old or entry.new
  end

  local function setup(ctx)
    local group = ctx.create_augroup("review")
    local clear, drag_index = require("config.scrollbar.geometry").attach(ctx, group, bound_peer)
    require("config.scrollbar.mouse").attach(ctx, drag_index, bound_peer)
    local function invalidate(win)
      if api.nvim_win_is_valid(win) then
        clear(win)
        scheduler.invalidate_window(win)
      end
    end
    api.nvim_create_autocmd("User", {
      group = group,
      pattern = "ReviewDiffLayoutChanged",
      callback = function(ev)
        for _, win in ipairs(ev.data or {}) do
          invalidate(win)
        end
      end,
    })
    local pending, alive = {}, true
    ctx.add_cleanup(function()
      alive, cache, refresh = false, {}, nil
    end)
    -- DiffUpdated can fire for both panes in a single turn. Keep the tab
    -- that requested the refresh, even if focus moves before it runs.
    refresh = function(tab)
      if pending[tab] then
        return
      end
      pending[tab] = true
      vim.schedule(function()
        if not alive or not api.nvim_tabpage_is_valid(tab) then
          pending[tab] = nil
          return
        end
        local entry = cache[tab]
        for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
          if vim.wo[win].diff or (entry and (win == entry.left or win == entry.right)) then
            providers.refresh_window(win)
            invalidate(win)
          end
        end
        if entry and cache[tab] == entry and not (api.nvim_win_is_valid(entry.left) and M.pair(entry.left)) then
          cache[tab] = nil
        end
        pending[tab] = nil
      end)
    end

    api.nvim_create_autocmd("DiffUpdated", {
      group = group,
      callback = function()
        refresh(api.nvim_get_current_tabpage())
      end,
    })
    api.nvim_create_autocmd("OptionSet", {
      group = group,
      pattern = { "diff", "diffopt" },
      callback = function(ev)
        refresh(api.nvim_get_current_tabpage())
        if ev.match == "diffopt" then
          for tab in pairs(cache) do
            refresh(tab)
          end
        end
      end,
    })
    api.nvim_create_autocmd("WinClosed", {
      group = group,
      callback = function(ev)
        local win = tonumber(ev.match)
        clear(win)
        -- A three-way diff has no cached pair. Closing its third pane
        -- must restore both review columns.
        if api.nvim_win_is_valid(win) and vim.wo[win].diff then
          refresh(api.nvim_win_get_tabpage(win))
        end
      end,
    })
    api.nvim_create_autocmd("TabClosed", {
      group = group,
      callback = function()
        for tab in pairs(cache) do
          if not api.nvim_tabpage_is_valid(tab) then
            cache[tab] = nil
          end
        end
      end,
    })
  end

  if providers.get("review_diff") then
    providers.unregister("review_diff")
  end
  providers.register({
    name = "review_diff",
    refresh_owner = { window = "manager" },
    refresh_window = changes,
    setup = setup,
  })
end

return M
