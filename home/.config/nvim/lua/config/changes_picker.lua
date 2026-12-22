local M = {}
local Filter = require("config.picker_filter")
local ReviewMarks = require("config.review_marks")
local stats_ns = vim.api.nvim_create_namespace("changes_picker.line_stats")
local prefer_tree = true
local hide_reviewed = false
local folded = {}

local function unchecked_only(picker)
  return hide_reviewed and picker.opts.review_base ~= "branch"
end

local function folds(picker, query)
  if query ~= picker.changes_query then
    picker.changes_query, picker.changes_search_folds = query, {}
  end
  return query == "" and folded or picker.changes_search_folds
end

local function current_folds(picker)
  return folds(picker, vim.trim(picker.input.filter.pattern))
end

local function reveal(picker, file)
  if picker.opts.changes_tree and file then
    local closed = current_folds(picker)
    for parent in vim.fs.parents(file) do
      closed[parent] = nil
    end
  end
end

local function tree_rows(files, picker, query, expand_all)
  local matcher = require("snacks.picker.core.matcher").new(picker.opts.matcher)
  matcher:init(query)
  local searching = picker.opts.review_base ~= "branch" and query ~= ""
  local select_first = searching and picker.changes_query ~= query
  local closed = expand_all and {} or folds(picker, query)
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
        -- Grouping already filtered the files. Mark context-only parents
        -- the same way Snacks does for Explorer's keep_parents matcher.
        if searching then
          row.text = parent and parent.text .. "/" .. name or name
          row.child_match_only = matcher:match(row) == 0
        end
      end
      table.insert(rows, row)
      if select_first and Filter.is_match(row) then
        picker.list:set_target(#rows, 1, { force = true })
        select_first = false
      end
      if row.open then
        visit(node.children, row)
      end
    end
  end
  visit(root.children)
  return rows
end

local function review_title(picker)
  local done, total = picker.changes_review:count()
  local progress = ("%d/%s reviewed [c]"):format(done, picker.changes_files and total or "…")
  if (picker.changes_review.pending or 0) > 0 then
    progress = progress .. " · Verifying…"
  end
  if unchecked_only(picker) then
    progress = "Unchecked only [C] · " .. progress
  end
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

-- Measure the complete inventory, independent of the current search and folds.
local function resize(picker)
  if picker.closed or not picker.changes_files or not picker.opts.changes_width then
    return
  end
  local tree = picker.opts.changes_tree
  local rows = tree and tree_rows(picker.changes_files, picker, "", true) or picker.changes_files
  local width = 30
  for _, item in ipairs(rows) do
    local indent = tree and vim.fn.strdisplaywidth(Snacks.picker.format.tree(item, picker)[1][1]) or 0
    local name = vim.fn.strdisplaywidth(tree and item.name or item.text)
    -- List padding, review mark, status/arrow, icon and space before the counters.
    local size = indent + name + 5
    if item.dir then
      size = size + 2
    else
      local counts = picker.changes_stats and stat_chunks(picker.changes_stats.files[item.file])
      size = size
        + 3
        + (tree and (picker.opts.formatters.file.icon_width or 2) or 0)
        + (counts and Snacks.picker.highlight.offset(counts, { char_idx = true }) or 8)
    end
    width = math.max(width, size)
  end
  if picker.opts.changes_width(width) and picker.shown then
    picker.layout:update()
  end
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
  vim.schedule(function()
    resize(picker)
  end)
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
      resize(picker)
      show_total(picker)
      picker.list:update({ force = true })
    end)
  end)
end

-- Keep the selection if possible. When it disappears, find the next file in
-- display order before regrouping folders changes the row numbers.
local function review_target(picker)
  local current = picker:current()
  if not current or not unchecked_only(picker) then
    return current
  end
  local done, total = picker.changes_review:count(current)
  if done < total then
    return current
  end
  local list = picker.list
  local size = list:count()
  for offset = 1, size - 1 do
    local item = list:get((list.cursor + offset - 1) % size + 1)
    if not item.dir and picker.changes_review:count(item) == 0 then
      return item
    end
  end
end

local function redraw_reviews(refilter)
  if vim.in_fast_event() then
    return vim.schedule(function()
      redraw_reviews(refilter)
    end)
  end
  for _, picker in ipairs(Snacks.picker.get({ tab = false })) do
    if picker.changes_review then
      review_title(picker)
      picker:update_titles()
      if refilter and picker.opts.review_base ~= "branch" then
        local target = review_target(picker)
        reveal(picker, target and target.file)
        Filter.redisplay(picker, target)
      else
        picker.list:update({ force = true })
      end
    end
  end
end

local function sync_reviews(picker, review, item)
  review:sync(item, function()
    if not picker.closed and picker.changes_review == review then
      redraw_reviews(unchecked_only(picker))
    end
  end)
  if (review.pending or 0) > 0 then
    review_title(picker)
    picker:update_titles()
  end
end

local function load_reviews(picker, review)
  vim.schedule(function()
    if picker.closed or picker.changes_review ~= review then
      return
    end
    sync_reviews(picker, review)
  end)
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
  local reader = require("config.changes_preview")
  local width = 34
  local function list_width()
    return math.min(width, math.floor((vim.o.columns - 4) * 3 / 7))
  end

  local options = vim.tbl_extend("force", opts, {
    config = function(config)
      config.changes_tree = prefer_tree
      if full then
        config.layouts = vim.deepcopy(config.layouts)
        config.layouts.default.layout[2].width = function()
          return vim.o.columns - 4 - list_width()
        end
        config.layouts.vertical.layout[3].height = 4 / 7
        config.changes_width = function(value)
          local previous = list_width()
          width = value
          return previous ~= list_width() and vim.o.columns >= 120
        end
      end
    end,
    focus = "list",
    layout = { fullscreen = full },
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
    on_change = function(picker, item)
      if not item then
        reader.leave(picker)
      end
    end,
    on_close = function(picker)
      if picker.tree_wheel then
        vim.on_key(nil, picker.tree_wheel)
      end
      if picker.review_autocmd then
        pcall(vim.api.nvim_del_autocmd, picker.review_autocmd)
      end
      stop_stats(picker)
      reader.clear(picker)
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
      local filtered = unchecked_only(picker)
      local function unchecked(item)
        return picker.changes_review:count(item) == 0
      end
      local function rows(files)
        -- Keep the inventory intact for review progress, folder marks and stats.
        if filtered then
          files = vim.tbl_filter(unchecked, files)
        end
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
        load_reviews(picker, review)
        redraw_reviews()
        return rows(result)
      end
      return function(emit)
        local files = {}
        result(function(item)
          review:add(item)
          table.insert(files, item)
          if not tree and (not filtered or unchecked(item)) then
            emit(Snacks.picker.util.shallow_copy(item))
          end
        end)
        set_files(picker, files)
        load_reviews(picker, review)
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
        parts[#parts + 1] = { item.text, checked and "Comment" or nil }
      elseif item.dir then
        parts[#parts + 1] = { item.open and "▾ " or "▸ ", "SnacksPickerTree" }
        parts[#parts + 1] = { item.name, checked and "Comment" or "SnacksPickerDirectory" }
      else
        if checked then
          item = vim.tbl_extend("force", item, { filename_hl = "Comment" })
        end
        vim.list_extend(parts, Snacks.picker.format.git_status(item, picker))
      end
      local offset = Snacks.picker.highlight.offset
      local available = vim.api.nvim_win_get_width(picker.list.win.win)
        - 2
        - (counts and offset(counts, { char_idx = true }) or 0)
      local overflow = offset(parts, { char_idx = true }) - available
      if overflow > 0 then
        for i = #parts, 1, -1 do
          local label = parts[i][1]
          if label and label:find("%S") then
            parts[i][1] = Snacks.picker.util.truncate(label, math.max(1, vim.api.nvim_strwidth(label) - overflow), true)
            break
          end
        end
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
      reader.leave(ctx.picker)
      if not ctx.item.dir then
        return preview(ctx)
      end
      ctx.preview:reset()
      local n = ctx.item.count
      local kind = unchecked_only(ctx.picker) and "unchecked"
        or ctx.picker.input.filter:is_empty() and "changed"
        or "matching"
      ctx.preview:set_lines({
        ctx.item.name .. "/",
        ("%d %s file%s"):format(n, kind, n == 1 and "" or "s"),
        ctx.item.open and "Enter to collapse" or "Enter to expand",
      })
    end,
    confirm = function(picker, item)
      if item and item.dir then
        return Filter.toggle_directory(picker, item, current_folds(picker))
      end
      if opts.open_diff then
        return switch_diff(picker, item)
      end
      return confirm(picker, item)
    end,
    actions = {
      preview_edit = function(picker, item)
        if item and not item.dir then
          confirm(picker, item, reader.line(picker))
        end
      end,
      preview_down = function(picker)
        reader.expand(picker, "down")
      end,
      preview_up = function(picker)
        reader.expand(picker, "up")
      end,
      preview_reset = function(picker)
        reader.expand(picker, "reset")
      end,
      preview_next = function(picker)
        reader.jump(picker, 1)
      end,
      preview_prev = function(picker)
        reader.jump(picker, -1)
      end,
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
        resize(picker)
        local file = item and (item.first_file or item.file)
        reveal(picker, file)
        Filter.redisplay(picker, file and { file = file })
      end,
      toggle_reviewed = function(picker, item)
        if item then
          local review = picker.changes_review
          sync_reviews(picker, review, item)
        end
      end,
      toggle_unchecked = function()
        hide_reviewed = not hide_reviewed
        redraw_reviews(true)
      end,
      refresh_changes = function(picker)
        stop_stats(picker)
        reader.clear(picker)
        picker.changes_files, picker.changes_stats = nil, nil
        show_total(picker)
        local current = picker:current({ resolve = false })
        picker.list:set_target()
        Filter.redisplay(picker, current)
      end,
      open_diff = function(picker, item)
        if item and not item.dir and opts.open_diff then
          switch_diff(picker, item)
        end
      end,
    },
    win = {
      preview = full and {
        keys = {
          ["<C-w>h"] = "focus_list",
          ["<C-w><C-h>"] = "focus_list",
          ["<Esc>"] = "focus_list",
          ["]h"] = "preview_next",
          ["[h"] = "preview_prev",
          J = "preview_down",
          K = "preview_up",
          zM = "preview_reset",
          c = "toggle_reviewed",
          C = "toggle_unchecked",
          d = "open_diff",
          o = "preview_edit",
        },
      } or nil,
      list = {
        keys = {
          c = "toggle_reviewed",
          C = full and "toggle_unchecked" or nil,
          ["<C-w>l"] = full and "focus_preview" or nil,
          ["<C-w><C-l>"] = full and "focus_preview" or nil,
          t = "toggle_tree",
          r = "refresh_changes",
          o = "edit_file",
          d = opts.open_diff and "open_diff",
        },
      },
    },
  })
  if full then
    options = Filter.configure(options, {
      folds = current_folds,
      reload = function(picker, item, restore)
        reveal(picker, item and item.file)
        picker:find({ on_done = restore })
      end,
    })
  end
  local picker = Snacks.picker(options)
  if full and picker and (opts.review_vcs or opts.changes_scopes) then
    local generation = 0
    picker.review_autocmd = vim.api.nvim_create_autocmd(
      { "BufWritePost", "FocusGained", "ShellCmdPost", "TermClose" },
      {
        callback = function()
          if picker.closed then
            return true
          end
          generation = generation + 1
          local token = generation
          vim.defer_fn(function()
            if not picker.closed and generation == token then
              picker:action("refresh_changes")
            end
          end, 180)
        end,
      }
    )
  end
  return picker
end

return M
