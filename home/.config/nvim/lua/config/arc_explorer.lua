local M = {}
local changes = require("config.review_changes")
M.tree_status = changes.arc_status

local function read_status(root, cwd, untracked, done)
  local cmd = { "arc", "status", "--json", "-u", untracked and "all" or "no", "--", "." }
  vim.system(
    cmd,
    { cwd = cwd, text = true, timeout = 15000 },
    vim.schedule_wrap(function(result)
      if result.code == 0 then
        local ok, data = pcall(vim.json.decode, result.stdout)
        if ok and type(data) == "table" and type(data.status) == "table" then
          return done(changes.arc_status(root, data.status))
        end
      end
      done()
    end)
  )
end

local function refresh_status(opts, ctx, root, checkout, base)
  local picker, cwd = ctx.picker, ctx.filter.cwd
  if picker._arc_redrawing then
    return
  end
  picker._arc_requests = picker._arc_requests or {}
  local current = picker._arc_requests[cwd]
  if current and current.base == base then
    current.pending = true
    return
  end

  local request = { base = base }
  picker._arc_requests[cwd] = request
  local function done(entries)
    if picker._arc_requests[cwd] ~= request then
      return
    end
    picker._arc_requests[cwd] = nil
    if picker.closed or picker.opts.modified or require("config.diff_base").get(checkout) ~= base then
      return
    end
    if entries and require("snacks.explorer.git")._update(cwd, entries) then
      picker.list:set_target()
      picker._arc_redrawing = true
      picker:find()
      picker._arc_redrawing = nil
    end
    if request.pending then
      refresh_status(opts, ctx, root, checkout, base)
    end
  end

  if not base then
    return read_status(root, cwd, opts.git_untracked, done)
  end
  -- Keep the comparison alive when a fold cancels the row finder.
  local entries = {}
  local task = require("snacks.picker.util.async").new(function()
    changes.finder(root and "arc" or "git", checkout, cwd, base, opts.git_untracked, ctx, true)(function(item)
      entries[#entries + 1] = item
    end)
  end)
  task:on("error", function(err)
    entries = nil
    Snacks.notify.error(tostring(err))
  end)
  task:on(
    "done",
    vim.schedule_wrap(function()
      done(entries)
    end)
  )
end

local function modified_files(ctx, scope, base)
  local search = require("snacks.picker.source.explorer").get_state(ctx.picker):setup(ctx)
  ctx.picker.matcher.opts.keep_parents = search
  if not scope then
    return function() end
  end
  local find = changes.finder(scope.vcs, scope.root, scope.cwd, base, true, ctx)
  return function(emit)
    -- Build just the changed paths, including ancestors that were deleted on disk.
    local tree = require("snacks.explorer.tree").new()
    local root = tree:find(scope.cwd)
    find(function(change)
      local path = vim.fs.relpath(scope.cwd, change.file)
      if path then
        change.path, change.cwd, change.scope, change.base = path, scope.cwd, scope, base
        local dir = root
        for name in path:gmatch("([^/]+)/") do
          dir = tree:child(dir, name, "directory")
          dir.dir = true
        end
        tree:child(dir, vim.fs.basename(path), "file").change = change
      end
    end)
    if not next(root.children) then
      return
    end
    local rows = {}
    tree:walk(root, function(node)
      local parent = rows[node.parent]
      local row = node.change or { file = node.path }
      row.parent, row.dir, row.open, row.last = parent, node.dir, node.dir, node.last
      row.text = row.path or vim.fs.relpath(scope.cwd, node.path)
      row.sort = parent and (parent.sort .. (node.dir and "!" or "#") .. node.name .. " ") or ""
      row.internal = not parent and search
      rows[node] = row
      emit(row)
    end, { all = true })
  end
end

function M.finder(opts, ctx, collapsed)
  local cwd = ctx.filter.cwd
  local scope = (opts.git_status or opts.modified) and changes.scope(cwd)
  local checkout = scope and scope.root
  local root = scope and scope.vcs == "arc" and checkout
  local base = checkout and require("config.diff_base").get(checkout)
  if opts.modified then
    return modified_files(ctx, scope, base)
  end
  local find
  if collapsed then
    find = function(cb)
      local status = checkout and require("snacks.explorer.tree"):find(cwd).status or nil
      cb({ text = cwd, file = cwd, dir = true, open = false, status = status })
    end
  else
    local tree_opts = (root or base) and vim.tbl_extend("force", opts, { git_status = false }) or opts
    find = require("snacks.picker.source.explorer").explorer(tree_opts, ctx)
  end
  if base or (root and vim.fn.executable("arc") == 1) then
    refresh_status(opts, ctx, root, checkout, base)
  end
  return find
end

return M
