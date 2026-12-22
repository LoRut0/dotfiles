local M = {}

function M.active(picker)
  local filter = picker.input.filter
  return not filter:is_empty() or filter.meta.searching
end

function M.is_match(item)
  return not item.child_match_only and (item.parent ~= nil or not item.internal)
end

local function move_to_match(picker, direction)
  local count = vim.v.count1
  if not M.active(picker) then
    -- Keep LazyVim's normal search direction outside a picker filter.
    local key = (direction == 1) == (vim.v.searchforward == 1) and "n" or "N"
    vim.cmd.normal({ args = { count .. key .. "zv" }, bang = true })
    return
  end

  local list = picker.list
  local size = list:count()
  if size == 0 then
    return
  end
  local wrap = vim.o.wrapscan
  local step = list.reverse and -direction or direction
  local distance = wrap and size or (step == 1 and size - list.cursor or list.cursor - 1)
  local matches = {}
  for offset = 1, distance do
    local index = (list.cursor + offset * step - 1) % size + 1
    if M.is_match(list:get(index)) then
      matches[#matches + 1] = index
      if #matches == count then
        break
      end
    end
  end
  local target = matches[count]
  if not target and wrap and #matches > 0 then
    target = matches[(count - 1) % #matches + 1]
  end
  if target then
    list:set_target(target, nil, { force = true })
    list:render()
  end
end

-- A path can occur under multiple workspace roots. Preserve its screen row
-- even if the new tree groups its ancestors differently.
function M.redisplay(picker, item, row, reload)
  row = row or picker.list.cursor - picker.list.top
  local pattern = picker.input.filter.pattern
  local function restore()
    if not item or picker.closed or picker:is_active() or picker.input.filter.pattern ~= pattern then
      return
    end
    for index = 1, picker.list:count() do
      local candidate = picker.list:get(index)
      if
        candidate.file == item.file
        and candidate.workspace_root == item.workspace_root
        and (candidate.dir or false) == (item.dir or false)
      then
        picker.list:set_target(index, math.max(1, index - row), { force = true })
        picker.list:render()
        return
      end
    end
  end
  if reload then
    return reload(picker, item, restore)
  end
  picker:find({ on_done = restore })
end

function M.toggle_directory(picker, item, closed)
  closed[item.file] = not closed[item.file] or nil
  picker.list:set_target()
  M.redisplay(picker, item)
end

local function open_filter(picker, item)
  local filter = picker.input.filter
  if filter:is_empty() then
    filter.meta.origin = { item = item, row = picker.list.cursor - picker.list.top }
  end
  Snacks.picker.actions.focus_input(picker)
end

-- Removing the Snacks mapping would leave native "i" on a read-only buffer.
local function ignore_insert() end

-- Each tree owns its folds and knows how to reveal a path after clearing.
-- A nil folds table delegates closing to the native Explorer tree.
function M.configure(opts, hooks)
  local function clear_filter(picker, item)
    local filter = picker.input.filter
    local origin = filter.meta.origin
    local row = picker.list.cursor - picker.list.top
    if not item and origin then
      item, row = origin.item, origin.row
    end
    picker:norm(function()
      if picker.closed then
        return
      end
      filter.meta.origin = nil
      local had_filter = M.active(picker)
      if picker.input.win:valid() then
        picker.input:set("", "")
      else
        filter.pattern, filter.search = "", ""
      end
      picker:focus("list")
      if hooks.hide_input then
        picker:toggle("input", { enable = false, focus = "list" })
      end
      if had_filter then
        M.redisplay(picker, item, row, hooks.reload)
      end
    end)
  end

  local confirm = opts.actions.confirm_filtered and "confirm_filtered" or "confirm"
  return vim.tbl_deep_extend("force", opts, {
    matcher = { sort_empty = false, fuzzy = false, smartcase = true },
    actions = {
      open_filter = open_filter,
      apply_filter = function(picker)
        -- Enter can arrive before Snacks processes the last TextChangedI.
        local field = picker.opts.live and "search" or "pattern"
        picker.input.filter[field] = picker.input:get()
        picker:find({ refresh = false })
        picker:focus("list")
      end,
      next_filter_match = function(picker)
        move_to_match(picker, 1)
      end,
      prev_filter_match = function(picker)
        move_to_match(picker, -1)
      end,
      clear_filter = clear_filter,
      cancel_filter = function(picker, item)
        if M.active(picker) then
          return clear_filter(picker, item)
        end
        Snacks.picker.actions.cancel(picker)
      end,
      close_filtered = function(picker, item)
        local dir = item and (item.dir and item or item.parent)
        local closed = dir and hooks.folds(picker, dir)
        if closed then
          if not closed[dir.file] then
            M.toggle_directory(picker, dir, closed)
          end
        elseif hooks.close then
          hooks.close(picker, item)
        end
      end,
    },
    win = {
      input = {
        keys = {
          ["<CR>"] = { "apply_filter", mode = { "i", "n" } },
          ["<Esc>"] = { "clear_filter", mode = { "i", "n" } },
        },
      },
      list = {
        keys = {
          ["/"] = "open_filter",
          i = ignore_insert,
          n = "next_filter_match",
          N = "prev_filter_match",
          ["<Esc>"] = "cancel_filter",
          ["<CR>"] = confirm,
          l = confirm,
          h = "close_filtered",
        },
      },
      preview = { keys = { i = ignore_insert } },
    },
  })
end

return M
