local M = {}
M.__index = M

-- Pickers for the same checkout and comparison share marks for this Neovim session.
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
  if marked[file.key] and marked[file.key] ~= version(file) then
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
    if marked[file.key] then
      done = done + 1
    end
  end
  return done, #files
end

function M:toggle(item)
  local done, total = self:count(item)
  for _, file in ipairs(self:members(item)) do
    marked[file.key] = done < total and (marked[file.key] or version(file)) or nil
  end
end

return M
