-- Only data crosses the control interface. The CLI calls dispatch via a fixed RPC expression.
local M = {}
local api, uv = vim.api, vim.uv
local identity

function M.directory()
  return vim.fn.stdpath("state") .. "/nvim-ctl"
end

function M.register()
  if identity or not vim.startswith(vim.v.servername, "/") then
    return
  end
  local pid = vim.fn.getpid()
  local dir = M.directory()
  vim.fn.mkdir(dir, "p", 448)
  local path = dir .. "/" .. pid .. ".json"
  local record = {
    pid = pid,
    name = vim.env.NVIM_CTL_NAME or ("nvim-" .. pid),
    instance = vim.env.NVIM_CTL_INSTANCE or tostring(uv.hrtime()),
    socket = vim.v.servername,
  }
  vim.env.NVIM_CTL_NAME, vim.env.NVIM_CTL_INSTANCE = nil, nil
  local temp = path .. ".tmp"
  assert(vim.fn.writefile({ vim.json.encode(record) }, temp) == 0)
  assert(uv.fs_rename(temp, path))
  identity = record
  api.nvim_create_autocmd("VimLeavePre", {
    once = true,
    callback = function()
      uv.fs_unlink(path)
    end,
  })
end

local function info()
  local data = vim.deepcopy(identity)
  data.cwd = vim.fn.getcwd(0)
  data.workspace = require("config.workspace").snapshot()
  data.zellij = vim.env.ZELLIJ_SESSION_NAME
  data.pane = vim.env.ZELLIJ_PANE_ID
  return data
end

local function status()
  local data = info()
  data.buffers = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      table.insert(data.buffers, { path = api.nvim_buf_get_name(buf), modified = vim.bo[buf].modified })
    end
  end
  local win = require("snacks.picker.core.main").new():get() or 0
  local pos = api.nvim_win_get_cursor(win)
  data.current = { path = api.nvim_buf_get_name(api.nvim_win_get_buf(win)), line = pos[1], byte_column = pos[2] + 1 }
  return data
end

local function location(raw)
  local path, row, col = raw:match("^(.-):(%d+):(%d+)$")
  if not path then
    path, row = raw:match("^(.-):(%d+)$")
  end
  return { path = require("config.workspace_file").path(path or raw), line = tonumber(row), col = tonumber(col) }
end

local function quickfix(items, title)
  assert(vim.islist(items), "Expected an array of locations")
  local entries = {}
  for _, item in ipairs(items) do
    local path = require("config.workspace_file").path(item.path)
    assert(vim.fn.filereadable(path) == 1, "Missing file: " .. path)
    local line, col = item.line or 1, item.column or 1
    assert(line >= 1 and col >= 1 and line % 1 == 0 and col % 1 == 0, "Invalid quickfix position")
    table.insert(entries, { filename = path, lnum = line, col = col, text = item.text or "" })
  end
  assert(vim.fn.setqflist({}, " ", { title = title or "Codex", items = entries }) == 0, "Cannot load quickfix")
  return vim.fn.getqflist({ id = 0, size = 0, title = 0 })
end

local function clients()
  local result = {}
  for _, client in ipairs(vim.lsp.get_clients()) do
    local opts = client.config.init_options or {}
    table.insert(result, {
      id = client.id,
      name = client.name,
      root = client.root_dir,
      database = opts.compilationDatabasePath,
      initialized = client.initialized,
    })
  end
  return result
end

function M.dispatch(request)
  assert(identity, "Editor is not registered, restart Neovim with the updated configuration")
  assert(not request.instance or request.instance == identity.instance, "Editor identity changed")
  local cmd, args = request.command, request.args
  if cmd == "info" then
    return info()
  elseif cmd == "status" then
    return status()
  elseif cmd == "workspace" then
    return require("config.workspace").change(table.remove(args, 1), args, request.persist)
  elseif cmd == "open" then
    require("config.chat_links").open_file(location(args[1]), request.split)
    return status().current
  elseif cmd == "explorer" then
    require("config.workspace").explore(false, true)
  elseif cmd == "reveal" then
    assert(vim.fn.isdirectory(args[1]) == 1, "Expected an existing directory")
    require("config.workspace").reveal_directory(args[1], true)
  elseif cmd == "quickfix" then
    return quickfix(request.items, request.title)
  elseif cmd == "diff" and args[1] == "changes" then
    require("config.source-control").open(false)
  elseif cmd == "diff" and (args[1] == "base" or args[1] == "clear") then
    return require("config.diff_base").pin(vim.fn.getcwd(0), args[2])
  elseif cmd == "lsp" and args[1] == "status" then
    return clients()
  elseif cmd == "lsp" and args[1] == "restart" then
    local name = args[2]
    -- Re-evaluate root_dir after generating a new compilation database.
    assert(vim.lsp.is_enabled(name), "LSP config is not enabled: " .. name)
    vim.lsp.enable(name, false)
    vim.lsp.enable(name, true)
  else
    error("Unknown control command")
  end
  return { ok = true }
end

return M
