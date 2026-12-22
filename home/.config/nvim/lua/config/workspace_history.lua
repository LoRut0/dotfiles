local M = {}
local uv, fn = vim.uv, vim.fn
local ffi = require("ffi")
ffi.cdef("int flock(int fd, int operation);")
local dir = fn.stdpath("state") .. "/workspaces/entries"
local reviews = (vim.env.XDG_STATE_HOME or (fn.expand("~") .. "/.local/state")) .. "/nvim-control/reviews"

local function warn(msg)
  vim.notify("Workspace: " .. tostring(msg), vim.log.levels.WARN)
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return
  end
  local data = f:read("*a")
  f:close()
  local ok, value = pcall(vim.json.decode, data)
  if ok and type(value) == "table" then
    return value
  end
  warn("Invalid JSON in " .. path)
end

-- Merge only the fields changed by this editor. An OS lock is released on exit,
-- including abnormal termination. Both supported platforms provide flock(2).
local function update(id, change)
  fn.mkdir(dir, "p", 448)
  local fd, err = uv.fs_open(dir .. "/.lock", "a", 384)
  if not fd then
    return warn(err)
  end
  local temp
  local ok, failure = pcall(function()
    assert(ffi.C.flock(fd, 2) == 0, "cannot lock history")
    local key = type(id) == "function" and id() or id
    assert(key:match("^[a-f0-9]+$") or key:match("^pr%-%d+%-i%d+$"), "Invalid history ID")
    local path = dir .. "/" .. key .. ".json"
    local entry = read(path) or {}
    if change(entry) == false then
      return
    end
    local handle
    handle, temp = uv.fs_mkstemp(dir .. "/.entry-XXXXXX")
    assert(handle, temp)
    uv.fs_close(handle)
    assert(fn.writefile({ vim.json.encode(entry) }, temp, "b") == 0)
    assert(uv.fs_rename(temp, path))
    temp = nil
  end)
  uv.fs_close(fd)
  if not ok then
    if temp and vim.startswith(temp, dir .. "/.entry-") then
      uv.fs_unlink(temp)
    end
    warn(failure)
  end
end

local function valid_folders(folders)
  if not vim.islist(folders) then
    return false
  end
  for _, folder in ipairs(folders) do
    if
      type(folder) ~= "table"
      or type(folder.path) ~= "string"
      or folder.path:sub(1, 1) ~= "/"
      or (folder.name and type(folder.name) ~= "string")
    then
      return false
    end
  end
  return true
end

local function records()
  local result = {}
  for name in vim.fs.dir(reviews) do
    local id = name:match("^(pr%-%d+%-i%d+)%.json$")
    if id then
      local path = reviews .. "/" .. name
      local r = read(path)
      if
        r
        and r.name == id
        and type(r.pr) == "number"
        and type(r.iteration) == "number"
        and id == ("pr-%d-i%d"):format(r.pr, r.iteration)
        and type(r.root) == "string"
        and r.root:sub(1, 1) == "/"
        and type(r.base) == "string"
        and type(r.merge) == "string"
        and vim.islist(r.folders)
      then
        local folders = {}
        for _, rel in ipairs(r.folders) do
          if type(rel) == "string" then
            local full = vim.fs.normalize(r.root .. "/" .. rel, { expand_env = false })
            if vim.fs.relpath(r.root, full) then
              table.insert(folders, { path = full })
            end
          end
        end
        if #folders > 0 and #folders == #r.folders then
          result[id] = {
            id = id,
            folders = folders,
            root = r.root,
            base = r.base,
            merge = r.merge,
            updated = (uv.fs_stat(path) or { mtime = { sec = 0 } }).mtime.sec,
            title = ("PR #%d · iteration %d"):format(r.pr, r.iteration),
          }
        end
      end
    end
  end
  return result
end

local function roots(folders)
  return vim.tbl_map(function(f)
    return f.path
  end, folders)
end

local function identify(w)
  if w.path then
    return fn.sha256(w.path)
  end
  local paths = roots(w.folders)
  for id, record in pairs(records()) do
    if vim.deep_equal(paths, roots(record.folders)) then
      return id
    end
  end
  table.sort(paths)
  for name in vim.fs.dir(dir) do
    local id = name:match("^([a-f0-9]+)%.json$")
    local e = id and read(dir .. "/" .. name)
    if
      e
      and not e.hidden
      and not e.path
      and valid_folders(e.folders)
      and vim.deep_equal(paths, vim.fn.sort(roots(e.folders)))
    then
      return id
    end
  end
  return fn.sha256(vim.json.encode(paths) .. tostring(uv.hrtime()))
end

local function now()
  local sec, usec = uv.gettimeofday()
  return sec + usec / 1e6
end

function M.save(w, edit)
  local bases = vim.empty_dict()
  for _, folder in ipairs(w.folders) do
    local scope = require("config.review_changes").scope(folder.path)
    if scope then
      bases[scope.root] = require("config.diff_base").get(scope.root)
    end
  end
  update(function()
    w.key = w.key or identify(w)
    return w.key
  end, function(entry)
    -- Concurrent additions in another editor must survive a local folder edit.
    -- External workspace files already supply an authoritative folder list.
    if edit and not w.path and valid_folders(entry.folders) then
      local folders = vim.tbl_filter(function(folder)
        return folder.path ~= edit.remove
      end, entry.folders)
      if edit.add and not vim.tbl_contains(roots(folders), edit.add) then
        table.insert(folders, { path = edit.add })
      end
      w.folders = folders
      for root, base in pairs(entry.bases or {}) do
        if
          not bases[root]
          and vim.iter(folders):any(function(f)
            return vim.fs.relpath(root, f.path) ~= nil
          end)
        then
          bases[root] = base
        end
      end
    end
    if not vim.deep_equal(entry.folders, w.folders) or not vim.deep_equal(entry.bases, bases) then
      entry.progress = nil
    end
    entry.hidden, entry.folders, entry.path, entry.updated = nil, w.folders, w.path, now()
    entry.bases = bases
  end)
end

function M.base_changed(key, root, base)
  update(key, function(entry)
    if entry.hidden or not entry.folders then
      return false
    end
    entry.bases = entry.bases or vim.empty_dict()
    if vim.deep_equal(entry.bases[root], base) then
      return false
    end
    entry.bases[root] = base
    entry.progress, entry.updated = nil, now()
  end)
end

function M.progress(key, done, total, touch)
  if not key then
    return
  end
  update(key, function(entry)
    if entry.hidden or not entry.folders then
      return false
    end
    local progress = { done = done, total = total }
    if not touch and vim.deep_equal(entry.progress, progress) then
      return false
    end
    entry.progress = progress
    if touch then
      entry.updated = now()
    end
  end)
end

function M.forget(id)
  update(id, function(entry)
    entry.hidden = true
  end)
end

function M.list()
  local all = records()
  for name in vim.fs.dir(dir) do
    local id = name:match("^([a-f0-9]+)%.json$") or name:match("^(pr%-%d+%-i%d+)%.json$")
    if id then
      local entry = read(dir .. "/" .. name)
      if entry and entry.hidden then
        all[id] = nil
      elseif
        entry
        and valid_folders(entry.folders)
        and type(entry.updated) == "number"
        and (not entry.path or type(entry.path) == "string")
      then
        local record = all[id] or { id = id }
        record.folders, record.path, record.updated = entry.folders, entry.path, entry.updated
        record.progress, record.bases = entry.progress, entry.bases
        all[id] = record
      end
    end
  end
  local list = {}
  for id, e in pairs(all) do
    local first = e.folders[1]
    e.title = e.title
      or (e.path and vim.fs.basename(e.path))
      or (first and fn.fnamemodify(first.path, ":~"))
      or "Empty workspace"
    e.missing = e.path and fn.filereadable(e.path) == 0 or false
    for _, f in ipairs(e.folders) do
      if fn.isdirectory(f.path) == 0 then
        e.missing = true
      end
    end
    if id:match("^pr%-") and (not e.root or not uv.fs_stat(e.root .. "/.arc/HEAD")) then
      e.missing = true
    end
    list[#list + 1] = e
  end
  table.sort(list, function(a, b)
    return a.updated > b.updated
  end)
  return list
end

local function resume(e)
  local helper = fn.expand("~/.agents/skills/nvim-control/scripts/review.py")
  if not e.root or fn.filereadable(helper) == 0 then
    return warn("Unavailable: " .. e.title)
  end
  vim.ui.select({ "Cancel", "Resume" }, { prompt = "Resume " .. e.title .. " with nvim-control?" }, function(_, i)
    if i == 2 then
      vim.system(
        { "python3", helper, "resume", e.id },
        { text = true },
        vim.schedule_wrap(function(res)
          if res.code ~= 0 then
            warn(res.stderr)
          else
            vim.notify("Resumed " .. e.title)
          end
        end)
      )
    end
  end)
end

function M.pick()
  local function remove(picker, item)
    if not item then
      return
    end
    picker:close()
    vim.ui.select({ "Cancel", "Remove" }, { prompt = "Remove " .. item.entry.title .. " from history?" }, function(_, i)
      if i == 2 then
        M.forget(item.entry.id)
      end
      M.pick()
    end)
  end
  local items = {}
  for _, e in ipairs(M.list()) do
    local p = e.progress
    local status = type(p) == "table"
        and type(p.done) == "number"
        and type(p.total) == "number"
        and ("✓ %d/%d"):format(p.done, p.total)
      or (#e.folders == 1 and "1 folder" or ("%d folders"):format(#e.folders))
    local time = os.date("%Y-%m-%d %H:%M", math.floor(e.updated))
    local label = ("%s  ·  %s  ·  %s%s"):format(e.title, status, time, e.missing and "  [unavailable]" or "")
    table.insert(items, { text = label .. " " .. table.concat(roots(e.folders), " "), label = label, entry = e })
  end
  local keys = { ["<C-d>"] = { "forget_workspace", mode = { "i", "n" } } }
  return Snacks.picker({
    title = "Workspaces",
    items = items,
    format = function(item)
      return { { item.label } }
    end,
    layout = "select",
    show_empty = true,
    matcher = { sort_empty = false },
    actions = { forget_workspace = remove },
    win = { input = { keys = keys }, list = { keys = keys } },
    confirm = function(picker, item)
      picker:close()
      if not item then
        return
      end
      local e = item.entry
      vim.schedule(function()
        if e.missing and not e.path then
          return resume(e)
        end
        local ok, err = pcall(require("config.workspace").restore, e)
        if not ok then
          warn(err)
        end
      end)
    end,
  })
end

return M
