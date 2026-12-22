local M = {}
local ReviewMarks = require("config.review_marks")
local stats_ns = vim.api.nvim_create_namespace("changes_picker.line_stats")
local prefer_tree = true
local folded = {}

local function folds(picker, query)
  if query ~= picker.changes_query then
    picker.changes_query, picker.changes_search_folds = query, {}
  end
  return query == "" and folded or picker.changes_search_folds
end

local function tree_rows(files, picker, query)
  local matcher = require("snacks.picker.core.matcher").new(picker.opts.matcher)
  matcher:init(query)
  local closed = folds(picker, query)
  local root = { children = {}, dirs = {} }

  local function directory(parent, path, name, item)
    local node = parent.dirs[path]
    if not node then
      node = {
        row = { dir = true, file = path, name = name, scope = item.scope, first_file = item.file, count = 0 },
        children = {},
        dirs = {},
      }
      parent.dirs[path] = node
      table.insert(parent.children, node)
    end
    node.row.count = node.row.count + 1
    return node
  end

  for _, item in ipairs(files) do
    if matcher:match(item) > 0 then
      local parent, path = root, item.cwd or picker.opts.cwd
      local label = picker.opts.changes_scopes and item.scope.name or picker.opts.scope_label
      if label then
        parent = directory(root, path, label, item)
      end
      local relative = item.path:gsub("/+$", "")
      for part in relative:gmatch("([^/]+)/") do
        path = vim.fs.joinpath(path, part)
        parent = directory(parent, path, part, item)
      end
      local row = vim.tbl_extend("force", item, { name = vim.fs.basename(relative) })
      table.insert(parent.children, { row = row })
    end
  end

  local rows = {}
  local function visit(children, parent)
    table.sort(children, function(a, b)
      local x, y = a.row, b.row
      if x.dir ~= y.dir then
        return x.dir == true
      end
      if x.name == y.name then
        return x.file < y.file
      end
      return x.name < y.name
    end)
    for i, node in ipairs(children) do
      local name = node.row.name
      while node.children and #node.children == 1 and node.children[1].row.dir do
        node = node.children[1]
        name = name .. "/" .. node.row.name
      end
      local row = node.row
      row.parent, row.last = parent, i == #children
      if row.dir then
        row.name, row.text = name, row.file
        row.open = not closed[row.file]
      end
      table.insert(rows, row)
      if row.open then
        visit(node.children, row)
      end
    end
  end
  visit(root.children)
  return rows
end

local function redisplay(picker, file, dir)
  local offset = picker.list.cursor - picker.list.top
  picker:find({
    on_done = function()
      if picker.closed or picker:is_active() or not file then
        return
      end
      for item, index in picker:iter() do
        if item.file == file and item.dir == dir then
          picker.list:view(index, math.max(1, index - offset))
          return
        end
      end
    end,
  })
end

local function review_title(picker)
  local done, total = picker.changes_review:count()
  local progress = ("%d/%s reviewed [c]"):format(done, picker.changes_files and total or "…")
  local view = picker.opts.changes_tree and "Tree [t → List]" or "List [t → Tree]"
  picker.title = table.concat({ progress, picker.opts.title, view }, " · ")
end

local function stat_chunks(stat)
  if not stat or stat.unavailable or stat.binary then
    local label = not stat and "…" or stat.binary and "binary" or "—"
    return { { " " .. label .. " ", "Comment" } }
  end
  return {
    { " +" .. stat.added, "SnacksPickerGitStatusAdded" },
    { " −" .. stat.removed .. " ", "SnacksPickerGitStatusDeleted" },
  }
end

local function show_total(picker)
  if (picker.opts.review_vcs or picker.opts.changes_scopes) and picker.input.win:valid() then
    vim.api.nvim_buf_set_extmark(picker.input.win.buf, stats_ns, 0, 0, {
      id = 1,
      virt_text = stat_chunks(picker.changes_stats),
      virt_text_pos = "right_align",
      right_gravity = false,
      priority = 0,
    })
  end
end

local function stop_stats(picker)
  if picker.changes_stats_task then
    picker.changes_stats_task:abort()
    picker.changes_stats_task = nil
  end
end

local function set_files(picker, files)
  picker.changes_files = files
  if not (picker.opts.review_vcs or picker.opts.changes_scopes) then
    return
  end
  local async = require("snacks.picker.util.async")
  picker.changes_stats_task = async.new(function()
    local task = async.running()
    local stats = require("config.change_stats").collect(files, picker.opts)
    vim.schedule(function()
      if picker.closed or picker.changes_stats_task ~= task then
        return
      end
      picker.changes_stats_task = nil
      picker.changes_stats = stats
      show_total(picker)
      picker.list:update({ force = true })
    end)
  end)
end

local function redraw_reviews()
  if vim.in_fast_event() then
    return vim.schedule(redraw_reviews)
  end
  for _, picker in ipairs(Snacks.picker.get({ tab = false })) do
    if picker.changes_review then
      review_title(picker)
      picker:update_titles()
      picker.list:update({ force = true })
    end
  end
end

function M.open(opts)
  local overlay = vim.t.changes_position
    or require("config.diff_navigation").displayed_path()
    or (package.loaded["diffview.lib"] and require("diffview.lib").get_current_view())
  local function switch_diff(picker, item)
    if not item or item.dir or not opts.open_diff then
      return
    end
    local path = require("config.diff_navigation").displayed_path()
    if overlay and path == item.file then
      return picker:close()
    end
    opts.open_diff(picker, item)
  end
  local finder, preview, confirm = opts.finder, opts.preview, opts.confirm
  local full = opts.review_base ~= "branch"

  return Snacks.picker(vim.tbl_extend("force", opts, {
    config = function(config)
      config.changes_tree = prefer_tree
    end,
    focus = "list",
    show_empty = true,
    on_show = function(picker)
      show_total(picker)
      if full then
        local left, right = vim.keycode("<ScrollWheelLeft>"), vim.keycode("<ScrollWheelRight>")
        -- Wheel events target the window under the pointer, even when the preview has focus.
        picker.tree_wheel = vim.on_key(function(key)
          if key ~= left and key ~= right then
            return
          end
          if picker.opts.changes_tree and vim.fn.getmousepos().winid == picker.list.win.win then
            return ""
          end
        end)
      end
    end,
    on_close = function(picker)
      if picker.tree_wheel then
        vim.on_key(nil, picker.tree_wheel)
      end
      stop_stats(picker)
    end,
    matcher = { sort_empty = false },
    formatters = { file = { filename_only = true } },
    filter = {
      transform = function(picker, filter)
        -- Match file paths before grouping so a folded directory can contain a search result.
        if picker.opts.changes_tree then
          filter.search, filter.pattern = filter.pattern, ""
        end
      end,
    },
    finder = function(config, ctx)
      local picker, tree = ctx.picker, config.changes_tree
      local function rows(files)
        if tree then
          return tree_rows(files, picker, ctx.filter.search)
        end
        -- Snacks annotates each emitted row with its current match and index.
        return vim.tbl_map(Snacks.picker.util.shallow_copy, files)
      end
      if picker.changes_files then
        return rows(picker.changes_files)
      end
      local review = ReviewMarks.new(config)
      picker.changes_review = review
      review_title(picker)
      local result = finder(config, ctx)
      if type(result) == "table" then
        for _, item in ipairs(result) do
          review:add(item)
        end
        set_files(picker, result)
        redraw_reviews()
        return rows(result)
      end
      return function(emit)
        local files = {}
        result(function(item)
          review:add(item)
          table.insert(files, item)
          if not tree then
            emit(Snacks.picker.util.shallow_copy(item))
          end
        end)
        set_files(picker, files)
        redraw_reviews()
        if tree then
          for _, row in ipairs(rows(files)) do
            emit(row)
          end
        end
      end
    end,
    format = function(item, picker)
      local parts = Snacks.picker.format.tree(item, picker)
      local done, total = picker.changes_review:count(item)
      local checked = total > 0 and done == total
      local marker = checked and "✓ " or done > 0 and "◐ " or "  "
      local counts = not item.dir and picker.changes_stats and stat_chunks(picker.changes_stats.files[item.file])
      parts[#parts + 1] = { marker, checked and "DiagnosticOk" or "Comment" }
      if not item.name then
        parts[#parts + 1] = { item.status .. " ", "Comment" }
        local path = item.text
        if counts then
          local width = vim.api.nvim_win_get_width(picker.list.win.win)
          local offset = Snacks.picker.highlight.offset
          local available = width - offset(parts, { char_idx = true }) - offset(counts, { char_idx = true }) - 2
          path = Snacks.picker.util.truncate(path, math.max(available, 1), true)
        end
        parts[#parts + 1] = { path, checked and "Comment" or nil }
      elseif item.dir then
        parts[#parts + 1] = { item.open and "▾ " or "▸ ", "SnacksPickerTree" }
        parts[#parts + 1] = { item.name, checked and "Comment" or "SnacksPickerDirectory" }
      else
        if checked then
          item = vim.tbl_extend("force", item, { filename_hl = "Comment" })
        end
        vim.list_extend(parts, Snacks.picker.format.git_status(item, picker))
      end
      if counts then
        parts[#parts + 1] = {
          col = 0,
          virt_text = counts,
          virt_text_pos = "right_align",
          hl_mode = "combine",
        }
      end
      return parts
    end,
    preview = function(ctx)
      if not ctx.item.dir then
        return preview(ctx)
      end
      ctx.preview:reset()
      local n = ctx.item.count
      local kind = ctx.picker.input.filter:is_empty() and "changed" or "matching"
      ctx.preview:set_lines({
        ctx.item.name .. "/",
        ("%d %s file%s"):format(n, kind, n == 1 and "" or "s"),
        ctx.item.open and "Enter to collapse" or "Enter to expand",
      })
    end,
    confirm = function(picker, item)
      if item and item.dir then
        local closed = folds(picker, vim.trim(picker.input.filter.pattern))
        closed[item.file] = item.open or nil
        return redisplay(picker, item.file, true)
      end
      if opts.open_diff then
        return switch_diff(picker, item)
      end
      return confirm(picker, item)
    end,
    actions = {
      edit_file = function(picker, item)
        if item and not item.dir then
          return confirm(picker, item)
        end
        picker:action("confirm")
      end,
      toggle_tree = function(picker, item)
        local tree = not picker.opts.changes_tree
        prefer_tree, picker.opts.changes_tree = tree, tree
        review_title(picker)
        local file = item and (item.first_file or item.file)
        if tree and file then
          local closed = folds(picker, vim.trim(picker.input.filter.pattern))
          for parent in vim.fs.parents(file) do
            closed[parent] = nil
          end
        end
        redisplay(picker, file)
      end,
      toggle_reviewed = function(picker, item)
        if item then
          picker.changes_review:toggle(item)
          redraw_reviews()
        end
      end,
      refresh_changes = function(picker)
        stop_stats(picker)
        picker.changes_files, picker.changes_stats = nil, nil
        show_total(picker)
        picker.list:set_target()
        picker:find()
      end,
      open_diff = function(picker, item)
        if item and not item.dir and opts.open_diff then
          switch_diff(picker, item)
        end
      end,
    },
    win = {
      list = {
        keys = {
          c = "toggle_reviewed",
          t = "toggle_tree",
          r = "refresh_changes",
          o = "edit_file",
          d = opts.open_diff and "open_diff",
        },
      },
    },
  }))
end

return M
