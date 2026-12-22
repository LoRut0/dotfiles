local M = {}
M.__index = M

-- Legacy branch-only views have no stable comparison. Keep their marks local.
local marked = {}

local function version(file)
  local stat = vim.uv.fs_lstat(file.path)
  if not stat then
    return file.status
  end
  return table.concat({ file.status, stat.type, stat.size, stat.mtime.sec, stat.mtime.nsec }, "\0")
end

function M.new(opts)
  return setmetatable({
    cwd = opts.cwd,
    vcs = opts.review_vcs,
    persistent = opts.review_base ~= "branch" and (opts.review_vcs or opts.changes_scopes),
    workspace = opts.workspace_key,
    groups = {},
    scopes = opts.changes_scopes
      or (opts.review_root and { { root = opts.review_root, cwd = opts.cwd, vcs = opts.review_vcs } } or {}),
    verified = {},
    root = opts.review_root or opts.cwd,
    base = opts.review_base or "working",
    all = {},
    files = {},
    folders = {},
  }, M)
end

function M:add(item)
  if self.files[item.file] then
    return
  end
  local root = item.scope and item.scope.root or self.root
  local base = item.base and item.base.hash or self.base
  local file = { key = table.concat({ root, base, item.file }, "\0"), path = item.file, status = item.status }
  if self.persistent then
    local scope = self.groups[root]
    if not scope then
      scope = {
        root = root,
        vcs = item.scope and item.scope.vcs or self.vcs,
        base = base ~= "working" and base or nil,
        target = item.base and item.base.target,
        files = {},
      }
      self.groups[root] = scope
    end
    file.relative = assert(vim.fs.relpath(root, item.file))
    file.root = root
    scope.files[file.relative] = file.status
  elseif marked[file.key] and marked[file.key] ~= version(file) then
    marked[file.key] = nil
  end
  self.files[item.file] = { file }
  table.insert(self.all, file)

  local cwd = item.cwd or self.cwd
  local folders = self.folders[cwd] or {}
  self.folders[cwd] = folders
  for parent in vim.fs.parents(item.file) do
    folders[parent] = folders[parent] or {}
    table.insert(folders[parent], file)
    if parent == cwd then
      break
    end
  end
end

function M:members(item)
  if not item then
    return self.all
  end
  if item.dir then
    local folders = self.folders[item.scope and item.scope.cwd or self.cwd]
    return folders and folders[item.file] or {}
  end
  return self.files[item.file] or {}
end

function M:count(item)
  local files = self:members(item)
  local done = 0
  for _, file in ipairs(files) do
    if self.verified[file.path] or (not self.persistent and marked[file.key]) then
      done = done + 1
    end
  end
  return done, #files
end

-- Keep a refresh ordered behind a just-issued toggle, even when the picker
-- was closed and immediately reopened in another tab.
local queue = {}
local script = vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)), "../../review_marks.py")
local function run()
  local job = queue[1]
  if not job then
    return
  end
  local function finish(result)
    table.remove(queue, 1)
    local ok, err = pcall(job.callback, result)
    if not ok then
      vim.notify(tostring(err), vim.log.levels.ERROR)
    end
    run()
  end
  local request = job.build()
  local ok, err = pcall(
    vim.system,
    { "python3", script },
    { stdin = vim.json.encode(request), text = true, timeout = 60000 },
    vim.schedule_wrap(function(res)
      local decoded, data = pcall(vim.json.decode, res.stdout or "")
      if res.code == 0 and decoded then
        return finish(data)
      end
      finish({ verified = {}, errors = { res.stderr or "Review worker failed" } })
    end)
  )
  if not ok then
    finish({ verified = {}, errors = { tostring(err) } })
  end
end

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    if #queue > 0 then
      vim.wait(3000, function()
        return #queue == 0
      end, 10)
    end
  end,
})

function M:request(item)
  local request = { dir = vim.fn.stdpath("state") .. "/workspaces/reviews", groups = {} }
  local selected = {}
  if item then
    local done, total = self:count(item)
    request.clear = done == total
    for _, file in ipairs(self:members(item)) do
      if request.clear or not self.verified[file.path] then
        selected[file.root] = selected[file.root] or {}
        table.insert(selected[file.root], file.relative)
      end
    end
  end
  if not item then
    for _, scope in ipairs(self.scopes) do
      local group = self.groups[scope.root]
      if not group then
        local base = require("config.diff_base").get(scope.root)
        group = {
          root = scope.root,
          vcs = scope.vcs,
          base = base and base.hash,
          target = base and base.target,
          files = vim.empty_dict(),
        }
        self.groups[scope.root] = group
      end
      group.prefixes = group.prefixes or {}
      local relative = vim.fs.relpath(scope.root, scope.cwd)
      if relative then
        table.insert(group.prefixes, relative == "." and "" or relative .. "/")
      end
    end
  end
  for root, group in pairs(self.groups) do
    if not item or selected[root] then
      local copy = vim.tbl_extend("force", group, { selected = selected[root] })
      if item then
        copy.files = {}
        for _, path in ipairs(selected[root]) do
          copy.files[path] = group.files[path]
        end
      end
      table.insert(request.groups, copy)
    end
  end
  return request
end

function M:sync(item, redraw)
  if not self.persistent then
    if item then
      local done, total = self:count(item)
      for _, file in ipairs(self:members(item)) do
        marked[file.key] = done < total and (marked[file.key] or version(file)) or nil
      end
      redraw()
    end
    return
  end
  if self.incomplete then
    return
  end
  self.pending = (self.pending or 0) + 1
  local request
  table.insert(queue, {
    build = function()
      request = self:request(item)
      return request
    end,
    callback = function(data)
      self.pending = self.pending - 1
      if data.errors[1] then
        vim.notify("Review: " .. data.errors[1], vim.log.levels.WARN)
      end
      for _, group in ipairs(request.groups) do
        for relative in pairs(group.files) do
          self.verified[vim.fs.joinpath(group.root, relative)] = nil
        end
      end
      for _, path in ipairs(data.verified) do
        self.verified[path] = true
      end
      local count, total = self:count()
      require("config.workspace_history").progress(self.workspace, count, total, item ~= nil)
      redraw()
    end,
  })
  if #queue == 1 then
    run()
  end
end

return M
