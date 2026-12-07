local M = {}

function M.finder(vcs, root, cwd, base, untracked, ctx)
  local proc = require("snacks.picker.source.proc").proc
  local git = vcs == "git"
  local function read(args, sep, raw)
    return proc({ cmd = vcs, args = args, cwd = cwd, sep = sep, raw = raw }, ctx)
  end
  local diff = git and read({ "diff", "--relative", "--no-renames", "--name-status", "-z", base.hash, "--", "." }, "\0")
    or read({ "diff", "--name-status", "--relative=.", base.hash, "--", "." })
  return function(cb)
    local function emit(status, path)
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
    if not untracked then
      return
    end
    if git then
      read({ "ls-files", "--others", "--exclude-standard", "-z", "--", "." }, "\0")(function(item)
        emit("??", item.text)
      end)
    else
      local chunks = {}
      read({ "status", "--json", "-u", "all", "--", "." }, nil, true)(function(item)
        chunks[#chunks + 1] = item.text
      end)
      local ok, data = pcall(vim.json.decode, table.concat(chunks))
      for _, entry in ipairs(ok and data.status.untracked or {}) do
        local path = vim.fs.relpath(cwd, root .. "/" .. entry.path)
        if path then
          emit("??", path)
        end
      end
    end
  end
end

return M
