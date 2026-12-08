local M = {}
local arcadia = require("config.arcadia")
local changes_picker = require("config.changes_picker")
local changes = require("config.review_changes")

local function explorer_scope(picker, item)
  if item and item.scope then
    return item.scope
  end
  local cwd = (item and item.workspace_root) or picker:cwd()
  local dir = item and (item.dir and item.file or vim.fs.dirname(item.file)) or cwd
  local scope = changes.scope(dir)
  if scope and vim.fs.relpath(scope.root, cwd) then
    scope.cwd = cwd
  end
  return scope
end

function M.context()
  local cwd = vim.uv.cwd()
  local file = vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) or ""
  local path = file ~= "" and file or cwd
  for _, picker in ipairs(Snacks.picker.get()) do
    if picker:is_focused() and picker.opts.changes_scopes then
      local item = picker:current({ resolve = false })
      local scope = item and item.scope or picker.opts.changes_scopes[1]
      if scope then
        return scope.vcs, scope.vcs == "git" and scope.root or scope.cwd
      end
    end
    if picker:is_focused() and picker.opts.review_root then
      return picker.opts.review_vcs, picker.opts.cwd
    end
    if picker.opts.source == "explorer" and picker:is_focused() then
      local scope = explorer_scope(picker, picker:current({ resolve = false }))
      if scope then
        return scope.vcs, scope.vcs == "git" and scope.root or scope.cwd
      end
      return
    end
  end
  local view = package.loaded["diffview.lib"] and require("diffview.lib").get_current_view()
  if view then
    return "git", view.adapter.ctx.toplevel
  end
  local displayed = require("config.diff_navigation").displayed_path()
  if displayed then
    path = displayed
  end
  local arc_root = arcadia.find_root(path)
  if arc_root then
    local scope = arcadia.find_root(cwd) == arc_root and cwd or vim.fs.dirname(path)
    return "arc", scope
  end
  local git_root = vim.fs.root(path, ".git")
  if git_root then
    return "git", git_root
  end
  arc_root = arcadia.find_root(cwd)
  if arc_root then
    return "arc", cwd
  end
  git_root = vim.fs.root(cwd, ".git")
  if git_root then
    return "git", git_root
  end
end

local function lines(output)
  return vim.split(output, "\n", { plain = true, trimempty = true })
end

local function arc_items(scope, branch, ctx)
  local args = branch and { "diff", "-B", "--name-status", "--relative=." } or { "status", "--short", "-u", "all", "." }
  local read = require("snacks.picker.source.proc").proc({ cmd = "arc", args = args, cwd = scope }, ctx)
  return function(emit)
    read(function(item)
      local line = item.text
      local status, path
      if branch then
        status, path = line:match("^(%S+)%s+(.+)$")
      elseif #line >= 4 then
        status, path = line:sub(1, 2), line:sub(4)
      end
      if path then
        path = path:match(" -> (.+)$") or path:match("[^\t]+$") or path
        emit({
          text = path,
          file = vim.fs.normalize(scope .. "/" .. path),
          path = path,
          status = status,
        })
      end
    end)
  end
end

local function changes_preview(ctx, scope, branch, vcs)
  vcs = vcs or "arc"
  local item = ctx.item
  if item.status == "??" then
    return Snacks.picker.preview.file(ctx)
  end
  local commands = {}
  if branch then
    commands[#commands + 1] = { cmd = { "arc", "diff", "-B", "--no-color", "--relative=.", "--", item.path } }
  else
    if item.status:sub(2, 2) ~= " " then
      commands[#commands + 1] = {
        title = "Unstaged changes",
        cmd = {
          vcs,
          "diff",
          "--no-color",
          vcs == "git" and "--relative" or "--relative=.",
          "--",
          "./" .. item.path,
        },
      }
    end
    if item.status:sub(1, 1) ~= " " then
      commands[#commands + 1] = {
        title = "Staged changes",
        cmd = {
          vcs,
          "diff",
          "--cached",
          "--no-color",
          vcs == "git" and "--relative" or "--relative=.",
          "--",
          "./" .. item.path,
        },
      }
    end
  end
  local results, remaining = {}, #commands
  ctx.preview:reset()
  ctx.preview:set_lines({ "Loading diff…" })
  for index, command in ipairs(commands) do
    vim.system(command.cmd, { cwd = scope, text = true }, function(result)
      results[index] = result
      remaining = remaining - 1
      if remaining ~= 0 then
        return
      end
      vim.schedule(function()
        if not ctx.preview.win:valid() or ctx.preview.item ~= item then
          return
        end
        local output = {}
        for i, part in ipairs(results) do
          if part.code ~= 0 then
            output[#output + 1] = vim.trim(part.stderr or "arc diff failed")
          elseif part.stdout and part.stdout ~= "" then
            if commands[i].title then
              output[#output + 1] = commands[i].title
            end
            vim.list_extend(output, lines(part.stdout))
          end
        end
        ctx.preview:set_lines(#output > 0 and output or { "No text diff for this file" })
        ctx.preview:highlight({ ft = "diff" })
      end)
    end)
  end
end

local function open_file(picker, item)
  if not item then
    return
  end
  if vim.fn.filereadable(item.file) == 0 then
    return Snacks.notify.warn("File is absent from the working tree: " .. item.path)
  end
  picker:close()
  if vim.wo.diff or (package.loaded["diffview.lib"] and require("diffview.lib").get_current_view()) then
    vim.cmd.tabnew()
  end
  vim.cmd.edit(vim.fn.fnameescape(item.file))
end

local function changes_position(picker, item)
  if picker.opts.source == "explorer" then
    return {
      file = item.file,
      cursor = 1,
      row = 0,
      workspace = picker.opts.workspace_id ~= nil,
      vcs = item.scope.vcs,
      scope = item.scope.vcs == "git" and item.scope.root or item.scope.cwd,
    }
  end
  return {
    file = item.file,
    pattern = picker.input.filter.pattern,
    cursor = picker.list.cursor,
    row = picker.list.cursor - picker.list.top,
    workspace = picker.opts.changes_scopes ~= nil,
    vcs = picker.opts.review_vcs,
    scope = picker.opts.cwd,
  }
end

local function leave_picker(picker)
  if picker.opts.source == "explorer" then
    vim.api.nvim_set_current_win(picker.main)
  else
    picker:close()
  end
end

local function replace_origin(tab)
  if not vim.api.nvim_tabpage_is_valid(tab) or vim.api.nvim_get_current_tabpage() == tab then
    return
  end
  local lib = package.loaded["diffview.lib"]
  local view = lib and lib.tabpage_to_view(tab)
  if view then
    require("config.diff_navigation").close_companion(tab)
    view:close()
    lib.dispose_view(view)
  elseif vim.t[tab].changes_position then
    vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(tab))
  end
end

local function open_file_diff(picker, item, scope, revision)
  if not item then
    return
  end
  local deleted = item.status:find("D", 1, true) and vim.fn.filereadable(item.file) == 0
  if not deleted and vim.fn.filereadable(item.file) == 0 then
    return Snacks.notify.warn("File is absent from the working tree: " .. item.path)
  end
  local root = scope and scope.root or arcadia.find_root(item.file)
  local relative = vim.fs.relpath(root, item.file)
  local unstaged = item.status:sub(2, 2) ~= " " or item.status == "??"
  local base = revision and revision.hash or (unstaged and "index" or "HEAD")
  local vcs = scope and scope.vcs or "arc"
  local position = changes_position(picker, item)
  local token = {}
  picker.diff_request = token
  local function display(content)
    if picker.closed or picker.diff_request ~= token or not picker:is_focused() then
      return
    end
    if picker.opts.source == "explorer" and require("config.diff_base").get(root) ~= revision then
      return
    end
    leave_picker(picker)
    local origin = vim.api.nvim_get_current_tabpage()
    local diff_view = require("config.diff_view")
    local left_win, right_win = diff_view.pair(vim.api.nvim_get_current_win())
    if not left_win or (package.loaded["diffview.lib"] and require("diffview.lib").get_current_view()) then
      vim.cmd.tabnew()
      left_win = vim.api.nvim_get_current_win()
      vim.cmd("rightbelow vsplit")
      right_win = vim.api.nvim_get_current_win()
    end
    vim.t.changes_position = position
    local left_buf = vim.api.nvim_create_buf(false, true)
    local baseline = vim.split(content, "\n", { plain = true })
    if content:sub(-1) == "\n" then
      table.remove(baseline)
    end
    vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, #baseline > 0 and baseline or { "" })
    vim.api.nvim_buf_set_name(left_buf, ("[%s %s %d] %s"):format(vcs, base, left_buf, item.path))
    vim.bo[left_buf].buftype = "nofile"
    vim.bo[left_buf].bufhidden = "wipe"
    vim.bo[left_buf].swapfile = false
    vim.bo[left_buf].endofline = content:sub(-1) == "\n"
    vim.bo[left_buf].filetype = vim.filetype.match({ filename = item.file }) or ""
    vim.bo[left_buf].modifiable = false
    vim.bo[left_buf].readonly = true
    local working
    if deleted then
      working = vim.api.nvim_create_buf(false, true)
      vim.bo[working].bufhidden = "wipe"
      vim.bo[working].modifiable, vim.bo[working].readonly = false, true
    else
      working = vim.fn.bufadd(item.file)
      vim.fn.bufload(working)
    end
    diff_view.set_buffers(left_win, right_win, { left_buf, working })
    vim.api.nvim_set_current_win(right_win)
    require("config.diff_navigation").attach(left_win, right_win, {
      root = root,
      scope = item.cwd or position.scope,
      vcs = vcs,
      revisions = { base, "LOCAL" },
      paths = { relative, relative },
    })
    if picker.opts.source ~= "explorer" then
      replace_origin(origin)
    end
  end
  if
    item.status == "??"
    or item.status == "!!"
    or (revision and item.status == " A")
    or (base == "HEAD" and item.status:sub(1, 1) == "A")
  then
    return display("")
  end
  require("config.diff_navigation").read(vcs, root, base, relative, function(content, err)
    if content then
      display(content)
    elseif not picker.closed and picker.diff_request == token then
      Snacks.notify.error(err)
    end
  end)
end

local function open_arc(scope, branch, pattern)
  local root = arcadia.find_root(scope)
  return changes_picker.open({
    pattern = pattern,
    scope_label = root and root ~= scope and vim.fs.relpath(root, scope) or nil,
    review_root = not branch and root or nil,
    review_base = branch and "branch" or nil,
    review_vcs = "arc",
    cwd = scope,
    title = branch and "Arcadia branch changes" or "Arcadia working changes",
    finder = function(_, ctx)
      return arc_items(scope, branch, ctx)
    end,
    preview = function(ctx)
      changes_preview(ctx, scope, branch)
    end,
    open_diff = not branch and open_file_diff or nil,
    confirm = open_file,
  })
end

function M.git_base(root)
  local result = vim
    .system({ "git", "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" }, {
      cwd = root,
      text = true,
    })
    :wait(5000)
  local candidates = {
    result and result.code == 0 and vim.trim(result.stdout or "") or "",
    "origin/main",
    "origin/master",
    "origin/trunk",
    "main",
    "master",
    "trunk",
  }
  for _, candidate in ipairs(candidates) do
    if candidate ~= "" then
      local check = vim
        .system({ "git", "rev-parse", "--verify", "--quiet", candidate .. "^{commit}" }, {
          cwd = root,
          text = true,
        })
        :wait(5000)
      if check and check.code == 0 then
        return candidate
      end
    end
  end
end

local function open_review(vcs, scope, root, base, pattern)
  return changes_picker.open({
    pattern = pattern,
    scope_label = root ~= scope and vim.fs.relpath(root, scope) or nil,
    review_root = root,
    review_base = base.hash,
    review_vcs = vcs,
    title = "Changes against " .. base.label,
    cwd = scope,
    finder = function(_, ctx)
      return changes.finder(vcs, root, scope, base, true, ctx)
    end,
    preview = function(ctx)
      local item = ctx.item
      if item.status == "??" then
        return Snacks.picker.preview.file(ctx)
      end
      local cmd = { vcs, "diff", "--no-color", base.hash, "--", "./" .. item.path }
      return Snacks.picker.preview.cmd(cmd, ctx, { cwd = scope, ft = "diff" })
    end,
    confirm = open_file,
    open_diff = function(picker, item)
      open_file_diff(picker, item, { vcs = vcs, root = root }, base)
    end,
  })
end

local function open_change_diff(picker, item)
  if item.base or item.scope.vcs == "arc" or item.status == "  " or item.status == "!!" then
    return open_file_diff(picker, item, item.scope, item.base)
  end
  if item.status == "??" then
    -- Diffview honors this Git setting even for an explicitly selected file.
    local setting = vim
      .system({ "git", "config", "--get", "status.showUntrackedFiles" }, { cwd = item.scope.root })
      :wait(1000)
    if setting.code == 0 and vim.trim(setting.stdout) == "no" then
      return open_file_diff(picker, item, item.scope)
    end
  end
  local position = changes_position(picker, item)
  local origin = vim.api.nvim_get_current_tabpage()
  leave_picker(picker)
  require("diffview").open({ "-C" .. item.scope.root, "--selected-file=" .. item.file, "--", item.file })
  if vim.api.nvim_get_current_tabpage() ~= origin then
    vim.t.changes_position = position
    local view = require("diffview.lib").get_current_view()
    if view and picker.opts.source ~= "explorer" then
      view.emitter:once("file_open_post", function(_, entry)
        if entry.path == vim.fs.relpath(item.scope.root, item.file) then
          vim.schedule(function()
            if view:is_cur_tabpage() then
              replace_origin(origin)
            end
          end)
        end
      end)
    end
  end
end

function M.explorer_diff(picker, item)
  if not item or item.dir then
    return
  end
  local scope = explorer_scope(picker, item)
  if not scope then
    return Snacks.notify.warn("Open a file in an Arcadia or Git checkout")
  end
  local base = require("config.diff_base").get(scope.root)
  local token = {}
  picker.diff_request = token
  if item.scope and item.base == base then
    return open_change_diff(picker, item)
  end
  local path = vim.fs.relpath(scope.cwd, item.file)
  local selected = { file = item.file, path = path, cwd = scope.cwd, scope = scope, base = base, status = "  " }
  -- The full tree can be opened before its status badges have loaded.
  local ctx = picker.finder:ctx(picker)
  require("snacks.picker.util.async").new(function()
    changes.finder(scope.vcs, scope.root, scope.cwd, base, true, ctx, true, path)(function(change)
      if change.file == item.file then
        selected.status = change.status
      end
    end)
    vim.schedule(function()
      if
        not picker.closed
        and picker.diff_request == token
        and picker:is_focused()
        and require("config.diff_base").get(scope.root) == base
      then
        open_change_diff(picker, selected)
      end
    end)
  end)
end

local function open_changes(folders, pattern, git_root)
  local scopes = {}
  for _, folder in ipairs(folders) do
    local cwd = folder.path
    if vim.fn.isdirectory(cwd) == 1 then
      local scope = changes.scope(cwd)
      if scope then
        scope.name = folder.name or vim.fs.basename(cwd)
        scopes[#scopes + 1] = scope
      end
    end
  end
  if #scopes == 0 then
    return Snacks.notify.warn("No Git or Arc folders in this workspace")
  end
  return changes_picker.open({
    title = git_root and "Git working changes" or "Workspace changes",
    review_root = git_root,
    review_vcs = git_root and "git",
    cwd = git_root,
    pattern = pattern,
    changes_scopes = not git_root and scopes or nil,
    finder = function(_, ctx)
      return function(cb)
        local seen = {}
        for _, scope in ipairs(scopes) do
          if ctx.picker.closed then
            return
          end
          local base = require("config.diff_base").get(scope.root)
          local function add(item)
            local path = vim.fs.relpath(scope.cwd, item.file)
            if not path or seen[item.file] then
              return
            end
            seen[item.file] = true
            item.path, item.cwd, item.scope, item.base = path, scope.cwd, scope, base
            item.text = git_root and path or scope.name .. "/" .. path
            cb(item)
          end
          changes.finder(scope.vcs, scope.root, scope.cwd, base, true, ctx)(add)
        end
      end
    end,
    preview = function(ctx)
      local item = ctx.item
      if item.base and item.status ~= "??" then
        return Snacks.picker.preview.cmd(
          { item.scope.vcs, "diff", "--no-color", item.base.hash, "--", "./" .. item.path },
          ctx,
          { ft = "diff" }
        )
      end
      return changes_preview(ctx, item.cwd, false, item.scope.vcs)
    end,
    confirm = open_file,
    open_diff = open_change_diff,
  })
end

local function return_to_changes(position)
  local picker
  if position.workspace then
    local folders = require("config.workspace").folders()
    if folders then
      picker = open_changes(folders, position.pattern)
    end
  else
    picker = M.open_at(false, position.vcs, position.scope, position.pattern)
  end
  if not picker then
    return
  end
  local function restore()
    if picker.closed then
      return
    end
    local cursor = math.min(position.cursor, picker.list:count())
    for item, index in picker:iter() do
      if item.file == position.file then
        cursor = index
        break
      end
    end
    if cursor > 0 then
      picker.list:view(cursor, math.max(1, cursor - position.row))
    end
  end
  if picker:is_active() then
    picker.matcher.opts.on_done = function()
      if picker:is_active() then
        return
      end
      picker.matcher.opts.on_done = nil
      restore()
    end
  else
    restore()
  end
  return picker
end

function M.open(branch)
  if not branch and vim.t.changes_position then
    return return_to_changes(vim.t.changes_position)
  end
  if not branch then
    local folders = require("config.workspace").folders()
    if folders then
      return open_changes(folders)
    end
  end
  return M.open_at(branch, M.context())
end

function M.open_at(branch, vcs, scope, pattern)
  local root = vcs == "arc" and arcadia.find_root(scope) or scope
  local base = root and require("config.diff_base").get(root)
  if base and not branch then
    return open_review(vcs, scope, root, base, pattern)
  end
  if vcs == "arc" then
    return open_arc(scope, branch, pattern)
  end
  if vcs == "git" then
    if branch then
      local base = M.git_base(scope)
      if not base then
        return Snacks.notify.error("Could not find the Git base branch")
      end
      return vim.cmd({ cmd = "DiffviewOpen", args = { base .. "...HEAD" } })
    end
    return open_changes({ { path = scope } }, pattern, scope)
  end
  Snacks.notify.warn("Open a file in an Arcadia or Git checkout")
end

return M
