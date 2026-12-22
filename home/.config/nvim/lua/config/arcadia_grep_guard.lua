local M = {}
local cache = {}
local pending = {}
local timeout_seconds = 2
local cache_ms = 60000

-- Match the traversal options of Snacks grep, including flags after " -- ".
local function files_command(opts, search)
  local cmd = { "rg", "--files", "-0", "--glob=!.bare", "--glob=!.git" }
  for _, pattern in ipairs(opts.exclude or {}) do
    vim.list_extend(cmd, { "-g", "!" .. pattern })
  end
  cmd[#cmd + 1] = opts.hidden and "--hidden" or "--no-hidden"
  if opts.ignored then
    cmd[#cmd + 1] = "--no-ignore"
  end
  if opts.follow then
    cmd[#cmd + 1] = "--follow"
  end
  for _, ft in ipairs(type(opts.ft) == "string" and { opts.ft } or opts.ft or {}) do
    vim.list_extend(cmd, { "-t", ft })
  end
  for _, glob in ipairs(type(opts.glob) == "string" and { opts.glob } or opts.glob or {}) do
    vim.list_extend(cmd, { "-g", glob })
  end
  local _, args = Snacks.picker.util.parse(search)
  vim.list_extend(cmd, opts.args or {})
  vim.list_extend(cmd, args)
  cmd[#cmd + 1] = "--"
  return vim.list_extend(cmd, opts.dirs), #args > 0
end

local function stop(process)
  if process and not process:is_closing() then
    process:kill("sigterm")
  end
end

function M.cancel(picker)
  local check = pending[picker]
  pending[picker] = nil
  if check then
    stop(check.process)
  end
end

local function count_files(cmd, limit, done)
  local process, read_error
  local count = 0
  local function stdout(err, data)
    if err then
      read_error = err
    elseif data and count <= limit then
      -- NUL terminators count paths even across chunks and embedded newlines.
      for _ in data:gmatch("%z") do
        count = count + 1
        if count > limit then
          stop(process)
          break
        end
      end
    end
  end

  local options = { stdout = stdout, stderr = false, timeout = timeout_seconds * 1000 }
  -- Resolving workspace folders on a mount can take a full event-loop tick.
  vim.uv.update_time()
  local ok
  ok, process = pcall(vim.system, cmd, options, function(result)
    if count > limit then
      done(false)
    elseif result.code == 124 then
      done(nil, ("File count timed out after %d seconds."):format(timeout_seconds))
    elseif read_error or result.code > 1 or result.signal ~= 0 then
      done(nil, "Could not count files with ripgrep.")
    else
      done(true)
    end
  end)
  if not ok then
    done(nil, "Could not start ripgrep.")
    return
  end
  return process
end

function M.grep(opts, ctx)
  local picker = ctx.picker
  local limit = tonumber(vim.g.arcadia_grep_max_files) or 10000
  local cmd, has_args = files_command(opts, ctx.filter.search)
  local key = table.concat(cmd, "\0") .. "\0" .. limit

  -- Keep one check running while the user types a new search pattern.
  if pending[picker] and pending[picker].key == key then
    return {}
  end
  M.cancel(picker)
  if cache[key] == true then
    return require("snacks.picker.source.grep").grep(opts, ctx)
  end

  local check = { key = key }
  pending[picker] = check
  local finish = vim.schedule_wrap(function(allowed, reason)
    if pending[picker] ~= check then
      return
    end
    pending[picker] = nil
    if allowed ~= nil and cache[key] == nil then
      cache[key] = allowed
      vim.defer_fn(function()
        cache[key] = nil
      end, cache_ms)
    end
    if allowed then
      picker:find()
    else
      -- Leave the input editable while an inline rg flag is incomplete.
      if not has_args then
        picker:close()
      end
      reason = reason or ("Workspace contains more than %d files."):format(limit)
      Snacks.notify.warn("Local search blocked. " .. reason .. " Use \\sG to search indexed trunk.")
    end
  end)
  if cache[key] == false then
    finish(false)
  else
    check.process = count_files(cmd, limit, finish)
  end
  return {}
end

return M
