-- Run via nvim-ctl, without loading the editor configuration.
local uv = vim.uv
local usage = [=[nvim-ctl [--json] [--target NAME|PID|DIR] COMMAND
  list | status
  launch DIR [--name NAME] [--zellij tab|window|auto]   Default: tab in Codex's session
  workspace list | workspace set DIR...
  workspace add DIR [--persist] | workspace remove DIR [--persist]
  workspace open FILE | workspace save FILE
  open FILE[:LINE[:COLUMN]] [--split|--vsplit]
  explorer | reveal DIR
  diff base HASH | diff clear | diff changes
  quickfix load --stdin [--title TITLE]    JSON array of {path,line,column,text}
  lsp status | lsp restart NAME
Editor paths are relative to the selected editor's cwd. Launch and target paths
are relative to the caller. Use -- before arguments starting with a dash.]=]

-- Isolate blocking rpcrequest so a busy editor cannot stall discovery or the CLI.
if arg[1] == "--rpc" then
  local address = assert(arg[2])
  assert(vim.startswith(address, "/"), "Expected a local socket")
  local channel = vim.fn.sockconnect("pipe", address, { rpc = true })
  assert(channel > 0, "Editor unavailable")
  local request = vim.json.decode(io.read("*a"))
  local result = vim.rpcrequest(channel, "nvim_exec_lua", "return require('config.control').dispatch(...)", { request })
  io.write(vim.json.encode(result))
  return
end

local function call(server, request, timeout)
  request.instance = server.instance
  local result = vim
    .system({
      vim.v.progpath,
      "-u",
      "NONE",
      "-i",
      "NONE",
      "-n",
      "-l",
      arg[0],
      "--rpc",
      server.socket,
    }, { stdin = vim.json.encode(request), text = true })
    :wait(timeout or 6000)
  if result.code == 124 or result.signal ~= 0 then
    error("RPC timeout, check editor state before retrying")
  end
  assert(result.code == 0, vim.trim(result.stderr))
  return vim.json.decode(result.stdout)
end

local function list(wanted, target_pid)
  local dir = require("config.control").directory()
  local results = {}
  if not uv.fs_stat(dir) then
    return results
  end
  for file in vim.fs.dir(dir) do
    local pid = tonumber(file:match("^(%d+)%.json$"))
    if pid and (not target_pid or pid == target_pid) then
      local ok, entry = pcall(function()
        return vim.json.decode(vim.fn.readfile(dir .. "/" .. file)[1])
      end)
      if
        ok
        and type(entry) == "table"
        and entry.pid == pid
        and type(entry.socket) == "string"
        and (not wanted or wanted == entry.instance)
      then
        local stat = uv.fs_stat(entry.socket)
        local _, _, err = uv.kill(pid, 0)
        if stat and stat.type == "socket" and err ~= "ESRCH" then
          local alive, info = pcall(call, entry, { command = "info" }, 950)
          if alive and info.pid == pid then
            table.insert(results, info)
          else
            entry.unavailable = true
            table.insert(results, entry)
          end
        end
      end
    end
  end
  return results
end

local function select_server(target)
  local parent = vim.env.CODEX_DRAFT_SERVER or vim.env.NVIM
  if parent and not target then
    return { socket = parent }
  end
  local editors, candidates, paths = list(nil, tonumber(target)), {}, {}
  local path = uv.fs_realpath(target or uv.cwd())
  for _, editor in ipairs(editors) do
    if target and (editor.name == target or tostring(editor.pid) == target) then
      table.insert(candidates, editor)
    elseif
      path
      and not editor.unavailable
      and (path == uv.fs_realpath(editor.cwd) or vim.tbl_contains(editor.workspace.roots, path))
    then
      table.insert(paths, editor)
    end
  end
  if #candidates == 0 then
    candidates = paths
  end
  if #candidates ~= 1 then
    error((#candidates == 0 and "No matching editor" or "Ambiguous target") .. ". Use list and --target PID")
  end
  assert(not candidates[1].unavailable, "Editor is busy or unreachable")
  return candidates[1]
end

local function zellij(cmd, timeout)
  return vim
    .system(cmd, {
      text = true,
      env = { ZELLIJ = false, ZELLIJ_SESSION_NAME = false, ZELLIJ_PANE_ID = false, CODEX_DRAFT_SERVER = false },
    })
    :wait(timeout or 5000)
end

-- A shared Codex daemon can inherit another terminal's ZELLIJ_SESSION_NAME.
local function thread_title()
  local id = vim.env.CODEX_THREAD_ID
  if not id or id == "" then
    return
  end
  local home = vim.env.CODEX_HOME or (vim.env.HOME .. "/.codex")
  local index = io.open(home .. "/session_index.jsonl")
  if not index then
    return
  end
  local title
  for line in index:lines() do
    if line:find(id, 1, true) then
      local ok, row = pcall(vim.json.decode, line)
      if ok and type(row) == "table" and row.id == id and type(row.thread_name) == "string" then
        title = row.thread_name
      end
    end
  end
  index:close()
  return title
end

local function has_codex_pane(name, title)
  local panes = zellij({ "zellij", "-s", name, "action", "list-panes", "--json" }, 950)
  local ok, rows = pcall(vim.json.decode, panes.stdout)
  if panes.code ~= 0 or not ok or not vim.islist(rows) then
    return false
  end
  for _, pane in ipairs(rows) do
    local cmd = type(pane.pane_command) == "string" and pane.pane_command:match("^%S+")
    if
      not pane.is_plugin
      and not pane.exited
      and cmd
      and vim.fs.basename(cmd) == "codex"
      and type(pane.title) == "string"
      and (pane.title == title or vim.startswith(pane.title, title .. " | "))
    then
      return true
    end
  end
  return false
end

local function codex_session()
  local title = thread_title()
  if not title or title == "" or vim.fn.executable("zellij") == 0 then
    return
  end
  local sessions = zellij({ "zellij", "list-sessions", "--no-formatting" })
  local match
  for line in sessions.stdout:gmatch("[^\n]+") do
    local name, status = line:match("^(.+) %[(Created .+)$")
    if name and not status:find("EXITED") and has_codex_pane(name, title) then
      assert(not match or match == name, "Codex thread title matches multiple Zellij sessions")
      match = name
    end
  end
  return match
end

local function launch(opts)
  local cwd = uv.fs_realpath(opts.args[1])
  assert(cwd and vim.fn.isdirectory(cwd) == 1, "Invalid launch directory")
  local mode = opts.zellij or "tab"
  local session
  if mode ~= "window" then
    session = codex_session() or vim.env.ZELLIJ_SESSION_NAME
  end
  -- Detached sessions can accept new-tab without ever starting the command.
  if session == "" then
    session = nil
  elseif session then
    local clients = zellij({ "zellij", "-s", session, "action", "list-clients" })
    if clients.code ~= 0 or not ("\n" .. clients.stdout):match("\n%s*%d+%s") then
      session = nil
    end
  end
  if mode == "auto" then
    mode = session and "tab" or "window"
  end
  local token = vim.fn.sha256(tostring(uv.hrtime()) .. ":" .. vim.fn.getpid()):sub(1, 16)
  local name = opts.name or ("nvim-" .. token:sub(1, 8))
  assert(name:match("^[%a_][%w_.-]*$"), "Use a simple name starting with a letter or underscore")
  for _, editor in ipairs(list()) do
    assert(editor.name ~= name, "Editor already exists: " .. name)
  end
  local cmd
  if mode == "tab" then
    assert(session, "No attached Zellij session found. Use --zellij window for a separate macOS window")
    cmd = { "zellij", "-s", session, "action", "new-tab", "--cwd", cwd, "--name", name, "--close-on-exit" }
  else
    assert(mode == "window" and uv.os_uname().sysname == "Darwin", "Standalone windows require macOS")
    cmd = {
      "/usr/bin/open",
      "-n",
      "-a",
      vim.env.HOME .. "/Applications/Zellij.app",
      "--args",
      "terminal",
      "--standalone",
      "--working-directory",
      cwd,
      "--close-on-exit",
    }
  end
  vim.list_extend(
    cmd,
    { "--", "/usr/bin/env", "NVIM_CTL_NAME=" .. name, "NVIM_CTL_INSTANCE=" .. token, vim.v.progpath }
  )
  local result = zellij(cmd)
  assert(result.code == 0, "Zellij launch failed: " .. vim.trim(result.stderr))
  local ready
  vim.wait(15000, function()
    ready = list(token)[1]
    return ready and not ready.unavailable
  end, 100)
  assert(ready and not ready.unavailable, "Editor did not register in 15s. Check nvim-ctl list before retrying")
  assert(uv.fs_realpath(ready.cwd) == cwd, "Editor started in unexpected directory: " .. ready.cwd)
  return ready
end

local flags = { json = true, persist = true, stdin = true, split = true, vsplit = true, help = true }
local options = { target = true, title = true, name = true, zellij = true }
local function parse()
  local opts, i = { args = {} }, 1
  while i <= #arg do
    local key = arg[i]:match("^%-%-(.*)$")
    if key == "" then
      vim.list_extend(opts.args, arg, i + 1)
      break
    elseif not key then
      table.insert(opts.args, arg[i])
    elseif flags[key] then
      opts[key] = true
    elseif options[key] then
      i = i + 1
      opts[key] = assert(arg[i], "Missing --" .. key .. " value")
    else
      error("Unknown option: " .. arg[i])
    end
    i = i + 1
  end
  opts.command = table.remove(opts.args, 1)
  return opts
end

local function run()
  local opts = parse()
  local cmd, args = opts.command, opts.args
  if not cmd or opts.help or cmd == "help" then
    return usage
  end
  local counts = {
    list = 0,
    launch = 1,
    status = 0,
    open = 1,
    explorer = 0,
    reveal = 1,
    workspace = { list = 1, set = -1, add = 2, remove = 2, open = 2, save = 2 },
    diff = { changes = 1, clear = 1, base = 2 },
    quickfix = { load = 1 },
    lsp = { status = 1, restart = 2 },
  }
  local n = counts[cmd]
  if type(n) == "table" then
    n = n[args[1]]
  end
  assert(n and (#args == n or (n == -1 and #args >= 2)), usage)
  assert(not (opts.split or opts.vsplit) or cmd == "open", "Splits require open")
  assert(not (opts.stdin or opts.title) or cmd == "quickfix", "Use --stdin and --title with quickfix")
  assert(
    not opts.persist or (cmd == "workspace" and (args[1] == "add" or args[1] == "remove")),
    "Use --persist with workspace add or remove"
  )
  assert(not (opts.split and opts.vsplit), "Choose a single split direction")
  assert(not (opts.name or opts.zellij) or cmd == "launch", "Use --name and --zellij only with launch")
  assert(not opts.target or (cmd ~= "launch" and cmd ~= "list"), "Invalid --target")
  if cmd == "list" then
    return list()
  end
  if cmd == "launch" then
    return launch(opts)
  end
  if cmd == "quickfix" then
    assert(opts.stdin, "Pass --stdin with a JSON array")
    opts.items = vim.json.decode(io.read("*a"))
  end
  opts.split = opts.vsplit and "vsplit" or opts.split and "split" or nil
  return call(select_server(opts.target), opts)
end

local ok, result = pcall(run)
local json = vim.tbl_contains(arg, "--json")
if not ok then
  local message = tostring(result):gsub("^.-%.lua:%d+: ", "")
  io.stderr:write(json and vim.json.encode({ error = message }) or message, "\n")
  os.exit(1)
end
io.write(type(result) == "string" and result or json and vim.json.encode(result) or vim.inspect(result), "\n")
