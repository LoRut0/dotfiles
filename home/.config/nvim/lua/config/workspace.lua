local file = require("config.workspace_file")
local history = require("config.workspace_history")
local M = {}
local active
local next_id = 0

local function reveal_root(picker, path)
  picker.matcher.opts.on_done = function(matcher)
    if picker.closed or picker:is_active() then
      return
    end
    matcher.opts.on_done = nil
    for item, index in picker:iter() do
      if item.workspace_top and item.file == path then
        picker.list:view(index)
        break
      end
    end
  end
end

local function refresh_views(added)
  for _, picker in ipairs(Snacks.picker.get({ source = "explorer", tab = false })) do
    if picker.opts.workspace_id then
      if active and picker.opts.workspace_id == active.id then
        picker.title = active.path and vim.fs.basename(active.path) or "Workspace"
        if added and picker:on_current_tab() then
          reveal_root(picker, added)
        end
        picker:refresh()
      else
        picker:close()
      end
    elseif added and picker:on_current_tab() and (picker.opts.explorer_view or "cwd") == "cwd" then
      local workspace = active
      local focused = picker:is_focused()
      local tab = vim.api.nvim_get_current_tabpage()
      picker:close()
      -- Snacks tears down the old split on the next event-loop turn.
      vim.schedule(function()
        if
          active ~= workspace
          or vim.api.nvim_get_current_tabpage() ~= tab
          or Snacks.picker.get({ source = "explorer" })[1]
        then
          return
        end
        local opts = require("config.workspace_explorer").options(workspace)
        opts.explorer_view = "workspace"
        opts.focus = focused and "list" or false
        reveal_root(Snacks.explorer(opts), added)
      end)
    end
  end
end

local function activate(path, folders, added, key)
  next_id = next_id + 1
  active = { id = next_id, path = path, folders = folders, collapsed = {}, key = key }
  history.save(active)
  refresh_views(added)
end

local function find_folder(folders, path)
  for i, folder in ipairs(folders) do
    if folder.path == path then
      return i
    end
  end
end

local function load_folders(path)
  local doc = file.load(path)
  local seen = {}
  doc.folders = vim.tbl_filter(function(folder)
    if not seen[folder.path] then
      seen[folder.path] = true
      return true
    end
    return false
  end, doc.folders)
  return doc
end

local function open(path)
  path = file.path(path)
  activate(path, load_folders(path).folders)
end

local function add(path)
  path = file.path(path)
  assert(vim.fn.isdirectory(path) == 1, "Not a directory: " .. path)
  if not active then
    local cwd = file.path(vim.fn.getcwd(0))
    local folders = { { path = cwd } }
    if path ~= cwd then
      folders[#folders + 1] = { path = path }
    end
    activate(nil, folders, path)
    return
  end
  local doc = active.path and load_folders(active.path)
  local folders = doc and doc.folders or active.folders
  if not find_folder(folders, path) then
    if doc then
      file.add(doc, path)
    end
    folders[#folders + 1] = { path = path }
  end
  active.folders = folders
  history.save(active, { add = path })
  refresh_views(path)
end

local function remove(path)
  assert(active, "Open a workspace or add a folder first")
  path = file.path(path)
  local doc = active.path and load_folders(active.path)
  local folders = doc and doc.folders or active.folders
  local index = find_folder(folders, path)
  assert(index, "Folder is not in the workspace: " .. path)
  if doc then
    file.remove(doc, path)
  end
  table.remove(folders, index)
  active.folders = folders
  active.collapsed[path] = nil
  history.save(active, { remove = path })
  refresh_views()
end

local function save(path)
  assert(active, "Open a workspace or add a folder first")
  assert(not active.path, "This workspace is already saved at " .. tostring(active.path))
  path = file.path(path)
  if not vim.endswith(path, ".code-workspace") then
    path = path .. ".code-workspace"
  end
  file.save(path, active.folders)
  local previous = active.key
  active.path, active.key = path, nil
  history.save(active)
  if previous and active.key and previous ~= active.key then
    history.forget(previous)
  end
  refresh_views()
end

local function checked(action, value)
  if not value or value == "" then
    return
  end
  local ok, err = pcall(action, value)
  if not ok then
    vim.notify(tostring(err):gsub("^.-%.lua:%d+: ", ""), vim.log.levels.ERROR)
  end
end

local function input_command(name, action, prompt, completion)
  vim.api.nvim_create_user_command(name, function(opts)
    if opts.args ~= "" then
      checked(action, opts.args:gsub("\\([ \t])", "%1"))
    else
      Snacks.input({ prompt = prompt, completion = completion }, function(value)
        checked(action, value)
      end)
    end
  end, { nargs = "?", complete = completion, desc = prompt })
end

function M.key()
  return active and active.key
end

function M.base_changed(root, base)
  if not active then
    return
  end
  for _, folder in ipairs(active.folders) do
    local scope = require("config.review_changes").scope(folder.path)
    if scope and scope.root == root then
      history.base_changed(active.key, root, base)
      return
    end
  end
end

function M.restore(entry)
  local folders = entry.path and load_folders(entry.path).folders or entry.folders
  local bases = require("config.diff_base")
  local scopes = {}
  for _, folder in ipairs(folders) do
    local scope = require("config.review_changes").scope(folder.path)
    if scope then
      scopes[scope.root] = scope.vcs
    end
  end
  if entry.root then
    assert(scopes[entry.root] == "arc", "Missing PR checkout")
    local head = vim.system({ "arc", "rev-parse", "HEAD" }, { cwd = entry.root, text = true }):wait(5000)
    assert(head.code == 0 and vim.trim(head.stdout) == entry.merge, "PR worktree is at another revision")
  end
  local review = entry.progress ~= nil
  local pending = {}
  for root, vcs in pairs(scopes) do
    local base = entry.bases and entry.bases[root]
    if entry.root == root and not entry.bases then
      base = { hash = entry.base, label = entry.base:sub(1, 8) }
    end
    if base then
      if base.target then
        assert(type(base.target) == "string" and not base.target:match("^-"), "Invalid merge-base target")
        local result = vim.system({ vcs, "merge-base", base.target, "HEAD" }, { cwd = root, text = true }):wait(5000)
        assert(result.code == 0, "Cannot refresh merge base in " .. root)
        base.hash = vim.trim(result.stdout)
      end
      bases.verify(vcs, root, base.hash)
      review = true
    end
    pending[root] = base or false
  end
  for root, base in pairs(pending) do
    bases.restore(scopes[root], root, base or nil)
  end
  activate(entry.path, folders, nil, entry.id)
  if review and next(scopes) then
    return require("config.source-control").open_workspace(folders)
  end
  return M.explore(false, true, true)
end

function M.setup()
  vim.api.nvim_create_user_command("WList", history.pick, { desc = "Recent workspaces" })
  input_command("WOpen", open, "Open workspace", "file")
  input_command("WAdd", add, "Add folder to workspace", "dir")
  input_command("WSave", save, "Save workspace", "file")
  vim.api.nvim_create_user_command("WRemove", function(opts)
    if opts.args ~= "" then
      checked(remove, opts.args:gsub("\\([ \t])", "%1"))
    elseif active then
      vim.ui.select(active.folders, {
        prompt = "Remove folder from workspace",
        format_item = function(folder)
          return folder.name and (folder.name .. "  " .. folder.path) or folder.path
        end,
      }, function(folder)
        checked(remove, folder and folder.path)
      end)
    end
  end, {
    nargs = "?",
    desc = "Remove folder from workspace",
    complete = function(prefix)
      return vim
        .iter(active and active.folders or {})
        :map(function(folder)
          return folder.path
        end)
        :filter(function(path)
          return vim.startswith(path, prefix)
        end)
        :totable()
    end,
  })
  vim.api.nvim_create_user_command("WClose", function()
    active = nil
    refresh_views()
  end, { desc = "Close workspace" })
end

local function open_at_file(opts, folders, path)
  -- Prefer the most specific folder when workspace roots overlap.
  local realpath = file.path(path)
  local root, target
  for _, folder in ipairs(folders) do
    local relative = vim.fs.relpath(folder.path, path) or vim.fs.relpath(file.path(folder.path), realpath)
    if relative and (not root or #folder.path > #root) then
      root, target = folder.path, relative == "." and folder.path or vim.fs.joinpath(folder.path, relative)
    end
  end
  if not root then
    root, target = vim.fs.dirname(path), path
    opts = { cwd = root, explorer_view = opts.explorer_view }
  elseif opts.workspace_id then
    active.collapsed[root] = nil
  end

  -- Reveal this path even through hidden or ignored parents.
  opts.include = { target }
  for parent in vim.fs.parents(target) do
    if target == root or parent == root then
      break
    end
    table.insert(opts.include, parent)
  end
  require("snacks.explorer.tree"):show(target)
  local picker = Snacks.explorer(opts)
  -- Git and Arc can refresh the list asynchronously during the initial find.
  picker.matcher.opts.on_done = function(matcher)
    if picker.closed or picker:is_active() then
      return
    end
    matcher.opts.on_done = nil
    if not picker.input.filter:is_empty() then
      return
    end
    for item, index in picker:iter() do
      if item.file == target and (not opts.workspace_id or item.workspace_root == root) then
        picker.list:view(index)
        break
      end
    end
  end
  -- Small workspaces can finish matching before Snacks.explorer returns.
  local matcher = picker.matcher
  vim.schedule(function()
    if not picker.closed and matcher.opts.on_done then
      matcher.opts.on_done(matcher)
    end
  end)
  return picker
end

local function reload_folders()
  if active and active.path then
    checked(function(path)
      local folders = load_folders(path).folders
      if not vim.deep_equal(active.folders, folders) then
        active.folders = folders
        history.save(active)
        refresh_views()
      end
    end, active.path)
  end
end

function M.folders()
  reload_folders()
  return active and active.folders
end

function M.roots()
  if not active then
    return { file.path(vim.fn.getcwd(0)) }
  end
  reload_folders()
  return vim.tbl_map(function(folder)
    return folder.path
  end, active.folders)
end

function M.snapshot()
  return { path = active and active.path, roots = M.roots(), active = active ~= nil }
end

-- Unlike the interactive first :WAdd, never include an implicit cwd.
function M.change(action, paths, persist)
  if action == "set" then
    local folders = {}
    for _, value in ipairs(paths) do
      local path = file.path(value)
      assert(vim.fn.isdirectory(path) == 1, "Not a directory: " .. path)
      if not find_folder(folders, path) then
        folders[#folders + 1] = { path = path }
      end
    end
    assert(#folders > 0, "Provide one or more directories")
    activate(nil, folders)
  elseif action == "add" or action == "remove" then
    assert(persist or not (active and active.path), "Saved workspace: specify --persist to update the file")
    if action == "add" and not active then
      return M.change("set", paths)
    end
    local update = action == "add" and add or remove
    update(paths[1])
  elseif action == "open" then
    open(paths[1])
  elseif action == "save" then
    save(paths[1])
  else
    assert(action == "list", "Unknown workspace action")
  end
  return M.snapshot()
end

function M.reveal_directory(path, existing_only)
  path = file.path(path)
  local roots = M.roots()
  if not vim.iter(roots):any(function(root)
    return path == root or vim.fs.relpath(root, path) ~= nil
  end) then
    assert(not existing_only, "Add this directory to the workspace first")
    add(path)
  end
  local tab = vim.api.nvim_get_current_tabpage()
  vim.schedule(function()
    if vim.api.nvim_get_current_tabpage() ~= tab then
      return
    end
    local existing = Snacks.picker.get({ source = "explorer" })[1]
    if existing then
      existing:close()
    end
    vim.schedule(function()
      if vim.api.nvim_get_current_tabpage() ~= tab then
        return
      end
      local opts = active and require("config.workspace_explorer").options(active) or {}
      opts.explorer_view = active and "workspace" or "cwd"
      opts.focus = "list"
      require("snacks.explorer.tree"):open(path)
      open_at_file(opts, active and active.folders or { { path = roots[1] } }, path)
    end)
  end)
end

local function open_explorer(project, view, at_roots)
  local opts = {}
  if project then
    opts.cwd = LazyVim.root()
  elseif active then
    reload_folders()
    opts = require("config.workspace_explorer").options(active)
  end
  opts.explorer_view = view
  local path = vim.api.nvim_buf_get_name(0)
  if not at_roots and vim.bo.buftype == "" and vim.fn.filereadable(path) == 1 then
    local folders = opts.workspace_id and active.folders or { { path = opts.cwd or vim.fn.getcwd(0) } }
    return open_at_file(opts, folders, path)
  end
  return Snacks.explorer(opts)
end

function M.explore(project, ensure_open, at_roots)
  local view = project and "project" or (active and "workspace" or "cwd")
  local current = Snacks.picker.get({ source = "explorer" })[1]
  if not current then
    return open_explorer(project, view, at_roots)
  end
  local previous = current.opts.explorer_view or "cwd"
  if ensure_open and previous == view then
    return current
  end
  local tab = vim.api.nvim_get_current_tabpage()
  current:close()
  if previous ~= view then
    vim.schedule(function()
      if vim.api.nvim_get_current_tabpage() == tab and not Snacks.picker.get({ source = "explorer" })[1] then
        open_explorer(project, view, at_roots)
      end
    end)
  end
end

return M
