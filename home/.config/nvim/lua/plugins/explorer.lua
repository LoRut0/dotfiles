local function searching(picker)
  return picker.input.filter.meta.searching
end

local function collapsed(picker, item)
  local key = picker.opts.modified and "_collapsed_modified_dirs" or "_collapsed_search_dirs"
  picker[key] = picker[key] or {}
  local root = item.workspace_root or false
  picker[key][root] = picker[key][root] or {}
  return picker[key][root]
end

local function toggle_directory(picker, item)
  local dirs = collapsed(picker, item)
  dirs[item.file] = not dirs[item.file] or nil
  picker.list:set_target()
  picker:find()
end

local function move_to_match(picker, direction)
  local count = vim.v.count1
  if not searching(picker) then
    -- Keep LazyVim's normal search direction when the Explorer filter is off.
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
    local item = list:get(index)
    if not item.child_match_only and (item.parent or not item.internal) then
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

local function clear_filter(picker, item)
  item = item or picker._explorer_filter_origin
  local row = picker.list.cursor - picker.list.top
  picker:norm(function()
    if picker.closed then
      return
    end
    picker._explorer_filter_origin = nil
    picker._collapsed_search_dirs = nil
    local filter = picker.input.filter
    local had_filter = not filter:is_empty() or searching(picker)
    if picker.input.win:valid() then
      picker.input:set("", "")
    else
      filter.pattern, filter.search = "", ""
    end
    picker:toggle("input", { enable = false, focus = "list" })
    if not had_filter then
      return
    end

    local function restore_cursor()
      if not item or picker.closed or not filter:is_empty() then
        return
      end
      for candidate, index in picker:iter() do
        if candidate.file == item.file and candidate.workspace_root == item.workspace_root then
          picker.list:set_target(index, math.max(1, index - row), { force = true })
          picker.list:render()
          return
        end
      end
    end
    if item and item.parent and not picker.opts.modified then
      require("snacks.explorer.tree"):show(item.file)
      if item.workspace_root then
        return picker.opts.actions.workspace_fold_root(picker, { file = item.workspace_root }, false, restore_cursor)
      end
    end
    picker:find({ on_done = restore_cursor })
  end)
end

return {
  "folke/snacks.nvim",
  init = function()
    if not vim.g.vscode then
      require("config.workspace").setup()
    end
  end,
  keys = {
    {
      "<leader>e",
      function()
        require("config.workspace").explore()
      end,
      desc = "Explorer (Workspace or cwd)",
    },
    {
      "<leader>E",
      function()
        require("config.workspace").explore(true)
      end,
      desc = "Explorer (Root Dir)",
    },
  },
  opts = {
    picker = {
      sources = {
        explorer = {
          finder = require("config.arc_explorer").finder,
          hidden = false,
          ignored = {},
          show_empty = true,
          toggles = { modified = "Changes" },
          -- Following an opened file would clear the active explorer search.
          follow_file = false,
          transform = function(item, ctx)
            if ctx.filter:is_empty() and not ctx.picker.opts.modified then
              return
            end
            for dir in pairs(collapsed(ctx.picker, item)) do
              if item.file:sub(1, #dir + 1) == dir .. "/" then
                return false
              end
              if item.file == dir then
                item.open = false
              end
            end
          end,
          actions = {
            toggle_changes = function(picker)
              picker:action("toggle_modified")
              Snacks.config.picker.sources.explorer.modified = picker.opts.modified
            end,
            explorer_diff = function(picker, item)
              require("config.source-control").explorer_diff(picker, item)
            end,
            open_filter = function(picker, item)
              if picker.input.filter:is_empty() then
                picker._explorer_filter_origin = item
              end
              Snacks.picker.actions.focus_input(picker)
            end,
            apply_filter = function(picker)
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
              if not picker.input.filter:is_empty() or searching(picker) then
                return clear_filter(picker, item)
              end
              Snacks.picker.actions.cancel(picker)
            end,
            confirm_filtered = function(picker, item, action)
              if not picker.opts.modified and not searching(picker) then
                if item and item.workspace_top then
                  return picker.opts.actions.workspace_fold_root(picker, item, item.open)
                end
                return require("snacks.explorer.actions").actions.confirm(picker, item, action)
              end
              if not item then
                return
              end
              if item.dir then
                toggle_directory(picker, item)
              else
                Snacks.picker.actions.jump(picker, item, action)
              end
            end,
            close_filtered = function(picker, item)
              if not picker.opts.modified and not searching(picker) then
                if item and item.workspace_root then
                  local dir = (item.workspace_top or (item.dir and item.open)) and item or item.parent
                  if dir and dir.workspace_top then
                    return picker.opts.actions.workspace_fold_root(picker, dir, true)
                  end
                  picker:set_cwd(item.workspace_root)
                end
                return require("snacks.explorer.actions").actions.explorer_close(picker, item)
              end
              local dir = item and (item.dir and item or item.parent)
              if dir and not collapsed(picker, dir)[dir.file] then
                toggle_directory(picker, dir)
              end
            end,
            close_directories = function(picker)
              if not picker.opts.modified then
                return picker:action("explorer_close_all")
              end
              for item in picker:iter() do
                if item.dir then
                  collapsed(picker, item)[item.file] = true
                end
              end
              picker.list:set_target()
              picker:find()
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
                ["<leader>="] = "toggle_changes",
                ["="] = "explorer_diff",
                ["Z"] = "close_directories",
                ["/"] = "open_filter",
                ["i"] = "open_filter",
                ["n"] = "next_filter_match",
                ["N"] = "prev_filter_match",
                ["<Esc>"] = "cancel_filter",
                ["<CR>"] = "confirm_filtered",
                ["l"] = "confirm_filtered",
                ["h"] = "close_filtered",
              },
            },
          },
        },
      },
    },
  },
}
