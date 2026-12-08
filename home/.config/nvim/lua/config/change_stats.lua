local M = {}
local Async = require("snacks.picker.util.async")

local function run(cmd, opts)
  local task = Async.running()
  local result
  local started, process = pcall(vim.system, cmd, opts, function(res)
    result = res
    task:resume()
  end)
  if not started then
    return { code = -1 }
  end
  task:on("abort", function()
    if not result then
      process:kill("sigterm")
    end
  end)
  task:suspend()
  return result
end

local function git_stats(cwd, base)
  local opts = { cwd = cwd }
  local function numstat(ref)
    return run({ "git", "diff", "--numstat", "-z", "--no-renames", "--relative", ref, "--", "." }, opts)
  end
  local result = numstat(base or "HEAD")
  if result.code ~= 0 and not base and run({ "git", "rev-parse", "--verify", "--quiet", "HEAD" }, opts).code == 1 then
    -- In a new repository the working tree is compared with the empty tree.
    local empty = run({ "git", "hash-object", "-t", "tree", "--stdin" }, opts)
    if empty.code == 0 then
      result = numstat(vim.trim(empty.stdout))
    end
  end
  if result.code ~= 0 then
    return
  end
  local stats = {}
  for record in result.stdout:gmatch("[^%z]+") do
    local added, removed, path = record:match("^([%d%-]+)\t([%d%-]+)\t(.+)$")
    if path then
      stats[path] = added == "-" and { binary = true } or { added = tonumber(added), removed = tonumber(removed) }
    end
  end
  return stats
end

local function arc_stats(cwd, base)
  -- The stat graph is scaled. Zero-context hunk ranges give the exact counts,
  -- and SVN's Index header identifies each path even when it contains spaces.
  local stats, current = {}, nil
  local function line(s)
    local path = s:match("^Index: (.+)$")
    if path then
      current = { added = 0, removed = 0 }
      stats[path] = current
    elseif current then
      local old, new = s:match("^@@ %-%d+,?(%d*) %+%d+,?(%d*) @@")
      if old then
        current.added = current.added + (tonumber(new) or 1)
        current.removed = current.removed + (tonumber(old) or 1)
      elseif s == "(bin)" then
        current.binary = true
      end
    end
  end
  local pending = ""
  local ref = base == "branch" and "-B" or base or "HEAD"
  local result = run({ "arc", "diff", "--svn", "--no-color", "-U", "0", "--relative=.", ref, "--", "." }, {
    cwd = cwd,
    stdout = function(_, data)
      data = pending .. (data or "\n")
      local start = 1
      while true do
        local nl = data:find("\n", start, true)
        if not nl then
          pending = data:sub(start)
          -- Even a single added or removed line can span megabytes. Its prefix
          -- is enough to distinguish it from diff metadata in the next chunk.
          if pending:match("^[-+]") then
            pending = pending:sub(1, 1)
          end
          break
        end
        line(data:sub(start, nl - 1))
        start = nl + 1
      end
    end,
  })
  return result.code == 0 and stats or nil
end

-- Runs in a libuv worker so counting a large untracked file cannot stall the picker.
local function untracked_lines(path)
  local stat = vim.uv.fs_lstat(path)
  if stat and stat.type == "link" then
    return 1
  end
  local file = stat and stat.type == "file" and io.open(path, "rb")
  if not file then
    return
  end
  local lines, last = 0, nil
  while true do
    local chunk, err = file:read(65536)
    if not chunk then
      file:close()
      if not err then
        return lines + (last and last ~= 10 and 1 or 0)
      end
      return
    end
    if chunk:find("\0", 1, true) then
      file:close()
      return "binary"
    end
    local _, n = chunk:gsub("\n", "")
    lines, last = lines + n, chunk:byte(-1)
  end
end

function M.collect(files, opts)
  local total = { added = 0, removed = 0, files = {} }
  local function record(file, stat)
    total.files[file] = stat
    if stat.unavailable then
      total.unavailable = true
    elseif not stat.binary then
      total.added = total.added + stat.added
      total.removed = total.removed + stat.removed
    end
  end
  local scopes, untracked, seen = {}, {}, {}
  for _, item in ipairs(files) do
    if not seen[item.file] then
      seen[item.file] = true
      if item.status == "??" then
        table.insert(untracked, item.file)
      else
        local cwd = item.cwd or opts.cwd
        scopes[cwd] = scopes[cwd]
          or {
            vcs = item.scope and item.scope.vcs or opts.review_vcs,
            base = item.base and item.base.hash or opts.review_base,
            files = {},
          }
        scopes[cwd].files[item.path] = item.file
      end
    end
  end
  for cwd, scope in pairs(scopes) do
    local fetch = scope.vcs == "git" and git_stats or arc_stats
    local stats = fetch(cwd, scope.base)
    for path, file in pairs(scope.files) do
      -- A staged edit undone in the working copy has no net diff.
      record(file, stats and (stats[path] or { added = 0, removed = 0 }) or { unavailable = true })
    end
  end
  if #untracked > 0 then
    local task, count = Async.running(), nil
    local worker = vim.uv.new_work(untracked_lines, function(n)
      count = n
      task:resume()
    end)
    for _, file in ipairs(untracked) do
      worker:queue(file)
      task:suspend()
      record(file, { added = tonumber(count), removed = 0, binary = count == "binary", unavailable = count == nil })
    end
  end
  return total
end

return M
