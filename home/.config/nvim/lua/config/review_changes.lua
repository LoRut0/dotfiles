local M = {}

function M.scope(cwd)
  local arc = require("config.arcadia").find_root(cwd)
  local root = arc or vim.fs.root(cwd, ".git")
  if root then
    return { cwd = cwd, root = root, vcs = arc and "arc" or "git" }
  end
end

local codes = { modified = "M", typechange = "T", ["new file"] = "A", deleted = "D", renamed = "R", copied = "C" }

function M.arc_status(root, groups)
  local paths = {}
  for _, entry in ipairs(groups.staged or {}) do
    paths[entry.path] = (codes[entry.status] or "M") .. " "
  end
  for _, entry in ipairs(groups.changed or {}) do
    local staged = (paths[entry.path] or " "):sub(1, 1)
    paths[entry.path] = staged .. (codes[entry.status] or "M")
  end
  for _, entry in ipairs(groups.untracked or {}) do
    paths[entry.path] = "??"
  end
  for _, entry in ipairs(groups.ignored or {}) do
    paths[entry.path] = "!!"
  end
  for _, entry in ipairs(groups.unmerged or {}) do
    paths[entry.path] = "UU"
  end

  local entries = {}
  for path, status in pairs(paths) do
    entries[#entries + 1] = { file = root .. "/" .. path, status = status }
  end
  return entries
end

-- Stream working changes or the diff against the selected revision.
function M.finder(vcs, root, cwd, base, untracked, ctx, include_ignored, file)
  local proc = require("snacks.picker.source.proc").proc
  local git = vcs == "git"
  local pathspec = file and ((git and ":(literal)" or "./") .. file) or "."
  local function read(args, sep, raw)
    return proc({ cmd = vcs, args = args, cwd = cwd, sep = sep, raw = raw }, ctx)
  end
  local function arc_status()
    local args = { "status", "--json", "-u", untracked and "all" or "no" }
    if file and include_ignored then
      args[#args + 1] = "--ignored"
    end
    vim.list_extend(args, { "--", pathspec })
    local chunks = {}
    read(args, nil, true)(function(item)
      chunks[#chunks + 1] = item.text
    end)
    local ok, data = pcall(vim.json.decode, table.concat(chunks))
    return ok and data.status or {}
  end
  if not base then
    return function(cb)
      if git then
        local args = { "status", "--porcelain=v1", "-z", "--no-renames", untracked and "-uall" or "-uno" }
        if include_ignored then
          args[#args + 1] = "--ignored=matching"
        end
        vim.list_extend(args, { "--", pathspec })
        read(args, "\0")(function(item)
          cb({ file = vim.fs.joinpath(root, item.text:sub(4)), status = item.text:sub(1, 2) })
        end)
      else
        for _, item in ipairs(M.arc_status(root, arc_status())) do
          cb(item)
        end
      end
    end
  end
  local diff = git
      and read({ "diff", "--relative", "--no-renames", "--name-status", "-z", base.hash, "--", pathspec }, "\0")
    or read({ "diff", "--name-status", "--relative=.", base.hash, "--", pathspec })
  return function(cb)
    local seen = {}
    local function emit(status, path)
      -- A staged deletion may also have an untracked replacement at the same path.
      if seen[path] then
        return
      end
      seen[path] = true
      cb({ text = path, path = path, file = cwd .. "/" .. path, status = status })
    end
    local code
    diff(function(item)
      if git then
        if code then
          emit(" " .. code, item.text)
          code = nil
        else
          code = item.text
        end
      else
        local status, path = item.text:match("^(%u)%s+(.+)$")
        if path then
          emit(" " .. status, path)
        end
      end
    end)
    if git and include_ignored then
      read({ "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--", pathspec }, "\0")(
        function(item)
          emit("!!", item.text)
        end
      )
    end
    if not untracked then
      return
    end
    if git then
      read({ "ls-files", "--others", "--exclude-standard", "-z", "--", pathspec }, "\0")(function(item)
        emit("??", item.text)
      end)
    else
      for _, item in ipairs(M.arc_status(root, arc_status())) do
        if item.status == "??" or item.status == "!!" then
          local path = vim.fs.relpath(cwd, item.file)
          if path then
            emit(item.status, path)
          end
        end
      end
    end
  end
end

return M
