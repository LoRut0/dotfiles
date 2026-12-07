local M = {}
local arcadia = require("config.arcadia")
local changes_picker = require("config.changes_picker")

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
      local item = picker:current({ resolve = false })
      cwd = (item and item.workspace_root) or picker:cwd()
      path = cwd
      break
    end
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

local function run(cmd, cwd)
  local result = vim.system(cmd, { cwd = cwd, text = true }):wait(15000)
  if not result or result.code ~= 0 then
    Snacks.notify.error((result and vim.trim(result.stderr or "") or "Timed out") .. "\n" .. table.concat(cmd, " "))
    return
  end
  return result.stdout or ""
end

local function lines(output)
  return vim.split(output, "\n", { plain = true, trimempty = true })
end

local function arc_items(scope, branch)
  local cmd = branch and { "arc", "diff", "-B", "--name-status", "--relative=." }
    or { "arc", "status", "--short", "-u", "all", "." }
  local output = run(cmd, scope)
  if not output then
    return {}
  end
  local items = {}
  for _, line in ipairs(lines(output)) do
    local status, path
    if branch then
      status, path = line:match("^(%S+)%s+(.+)$")
    elseif #line >= 4 then
      status, path = line:sub(1, 2), line:sub(4)
    end
    if path then
      path = path:match(" -> (.+)$") or path:match("[^\t]+$") or path
      items[#items + 1] = {
        text = path,
        file = vim.fs.normalize(scope .. "/" .. path),
        path = path,
        status = status,
      }
    end
  end
  return items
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

local function open_file_diff(picker, item, review)
  if not item then
    return
  end
  local deleted = item.status:find("D", 1, true) and vim.fn.filereadable(item.file) == 0
  if not deleted and vim.fn.filereadable(item.file) == 0 then
    return Snacks.notify.warn("File is absent from the working tree: " .. item.path)
  end
  local root = review and review.root or arcadia.find_root(item.file)
  local relative = vim.fs.relpath(root, item.file)
  local unstaged = item.status:sub(2, 2) ~= " " or item.status == "??"
  local base = review and review.base.hash or (unstaged and "index" or "HEAD")
  local content = ""
  if
    item.status ~= "??"
    and not (review and item.status == " A")
    and not (base == "HEAD" and item.status:sub(1, 1) == "A")
  then
    content = run({ review and review.vcs or "arc", "show", (base == "index" and "" or base) .. ":" .. relative }, root)
    if content == nil then
      return
    end
  end

  local position = changes_position(picker, item)
  picker:close()
  vim.cmd.tabnew()
  vim.t.changes_position = position
  local left_win = vim.api.nvim_get_current_win()
  local left_buf = vim.api.nvim_create_buf(false, true)
  local baseline = vim.split(content, "\n", { plain = true })
  if content:sub(-1) == "\n" then
    table.remove(baseline)
  end
  vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, #baseline > 0 and baseline or { "" })
  vim.api.nvim_buf_set_name(
    left_buf,
    ("[%s %s %d] %s"):format(review and review.vcs or "Arc", base, left_buf, item.path)
  )
  vim.bo[left_buf].buftype = "nofile"
  vim.bo[left_buf].bufhidden = "wipe"
  vim.bo[left_buf].swapfile = false
  vim.bo[left_buf].endofline = content:sub(-1) == "\n"
  vim.bo[left_buf].filetype = vim.filetype.match({ filename = item.file }) or ""
  vim.bo[left_buf].modifiable = false
  vim.bo[left_buf].readonly = true
  vim.api.nvim_win_set_buf(left_win, left_buf)

  vim.cmd("rightbelow vsplit")
  if deleted then
    vim.cmd.enew()
    vim.bo.buftype = "nofile"
    vim.bo.bufhidden = "wipe"
    vim.bo.modifiable = false
  else
    vim.cmd.edit(vim.fn.fnameescape(item.file))
  end
  vim.cmd("windo diffthis")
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
    finder = function()
      return arc_items(scope, branch)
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
      return require("config.review_changes").finder(vcs, root, scope, base, true, ctx)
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
      open_file_diff(picker, item, { vcs = vcs, root = root, base = base })
    end,
  })
end

local function working_items(scope, ctx, add)
  local git = scope.vcs == "git"
  local cmd = git and { "status", "--porcelain=v1", "-z", "--no-renames", "-uall", "--", "." }
    or { "status", "--json", "-u", "all", "--", "." }
  local read = require("snacks.picker.source.proc").proc({
    cmd = scope.vcs,
    args = cmd,
    cwd = scope.cwd,
    sep = git and "\0" or nil,
    raw = not git,
  }, ctx)
  if git then
    read(function(entry)
      add({ status = entry.text:sub(1, 2), file = scope.root .. "/" .. entry.text:sub(4) })
    end)
  else
    local chunks = {}
    read(function(entry)
      chunks[#chunks + 1] = entry.text
    end)
    local ok, data = pcall(vim.json.decode, table.concat(chunks))
    if ok and data.status then
      for _, item in ipairs(require("config.arc_explorer").tree_status(scope.root, data.status)) do
        add(item)
      end
    end
  end
end

local function open_changes(folders, pattern, git_root)
  local scopes = {}
  for _, folder in ipairs(folders) do
    local cwd = folder.path
    if vim.fn.isdirectory(cwd) == 1 then
      local arc = arcadia.find_root(cwd)
      local root = arc or vim.fs.root(cwd, ".git")
      if root then
        scopes[#scopes + 1] =
          { cwd = cwd, root = root, vcs = arc and "arc" or "git", name = folder.name or vim.fs.basename(cwd) }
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
          if base then
            require("config.review_changes").finder(scope.vcs, scope.root, scope.cwd, base, true, ctx)(add)
          else
            working_items(scope, ctx, add)
          end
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
    open_diff = function(picker, item)
      if item.base or item.scope.vcs == "arc" then
        return open_file_diff(
          picker,
          item,
          item.base and { root = item.scope.root, vcs = item.scope.vcs, base = item.base }
        )
      end
      local position = changes_position(picker, item)
      local origin = vim.api.nvim_get_current_tabpage()
      picker:close()
      vim.cmd({
        cmd = "DiffviewOpen",
        args = { "-C" .. item.scope.root, "--", vim.fs.relpath(item.scope.root, item.file) },
      })
      if vim.api.nvim_get_current_tabpage() ~= origin then
        vim.t.changes_position = position
      end
    end,
  })
end

local function return_to_changes(position)
  if package.loaded["diffview.lib"] and require("diffview.lib").get_current_view() then
    vim.cmd("DiffviewClose")
  else
    vim.cmd.tabclose()
  end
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
