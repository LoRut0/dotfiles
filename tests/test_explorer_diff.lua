-- Run from the dotfiles root with Snacks and Diffview installed.
local api, fn = vim.api, vim.fn
local repo = fn.getcwd()
for _, plugin in ipairs({ "snacks.nvim", "diffview.nvim", "plenary.nvim" }) do
  vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/" .. plugin)
end
vim.opt.rtp:prepend(repo .. "/home/.config/nvim")
vim.g.mapleader = "\\"
local tmp = fn.tempname()
fn.mkdir(tmp, "p")
tmp = vim.uv.fs_realpath(tmp)
vim.env.XDG_DATA_HOME = tmp .. "/data"
vim.env.XDG_STATE_HOME = tmp .. "/state"
local function git(cwd, ...)
  local result = vim.system({ "git", ... }, { cwd = cwd, text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

local function run()
  local checkout, other = tmp .. "/first", tmp .. "/second"
  git(tmp, "clone", "--quiet", "--local", repo, checkout)
  git(tmp, "init", "--quiet", other)
  git(other, "config", "status.showUntrackedFiles", "no")
  local scope = checkout .. "/home/.config/nvim"
  local modified, staged, new = scope .. "/stylua.toml", scope .. "/staged.txt", other .. "/new [file].txt"
  local clean, deleted = scope .. "/lazyvim.json", scope .. "/removed/old.txt"
  local original = fn.readfile(modified)
  -- A saved tree gives the comparison a file and directory absent from the working copy.
  fn.mkdir(vim.fs.dirname(deleted), "p")
  fn.writefile({ "historical line" }, deleted)
  fn.writefile({ "historical init" }, clean)
  git(scope, "add", "--", "removed", "lazyvim.json")
  local revision = { hash = git(scope, "write-tree"), label = "baseline" }
  git(scope, "restore", "--source=HEAD", "--staged", "--worktree", "--", "removed", "lazyvim.json")
  fn.writefile({ "working change" }, modified)
  fn.writefile({ "staged change" }, staged)
  git(scope, "add", "--", "staged.txt")
  fn.writefile({ "untracked change" }, new)

  local base
  require("config.diff_base").get = function(root)
    return root == checkout and base or nil
  end
  local options = vim.deepcopy(require("plugins.explorer").opts)
  options.picker.sources.explorer.diagnostics = false
  require("snacks").setup(options)
  vim.cmd("runtime plugin/diffview.lua")
  require("diffview").setup(vim.tbl_extend("force", require("plugins.source-control").opts, { use_icons = false }))
  vim.cmd.edit(fn.fnameescape(modified))
  local workspace = require("config.workspace")
  workspace.setup()
  vim.cmd.cd(fn.fnameescape(scope))
  vim.cmd.WAdd(fn.fnameescape(other))
  local picker = workspace.explore()
  local function rows()
    assert(
      vim.wait(4000, function()
        return picker.shown and not picker:is_active() and not picker.list.paused
      end, 10),
      "explorer timed out"
    )
    local ret = {}
    for item, index in picker:iter() do
      ret[item.file] = { item = item, index = index }
    end
    return ret
  end
  local function key(keys)
    picker:focus("list")
    fn.feedkeys(vim.keycode(keys), "xt")
  end
  local function reopen()
    local win = picker.list.win.win
    workspace.explore()
    assert(picker.closed and vim.wait(1000, function()
      return not api.nvim_win_is_valid(win)
    end))
    picker = workspace.explore()
  end
  local function select_file(file)
    local row = assert(rows()[file], "missing " .. file)
    picker:focus("list")
    picker.list:set_target(row.index, nil, { force = true })
    picker.list:render()
    assert(picker:current().file == file)
  end
  local function files(expected)
    local actual = {}
    for file, entry in pairs(rows()) do
      if not entry.item.dir then
        actual[file] = entry.item.status
      end
    end
    assert(vim.deep_equal(actual, expected), vim.inspect(actual))
  end
  local origin = api.nvim_get_current_tabpage()
  local function open(file, content, native, missing)
    select_file(file)
    key("=")
    local nav = require("config.diff_navigation")
    assert(
      vim.wait(5000, function()
        return nav.displayed_path() == file
      end, 10),
      "diff did not open for " .. file
    )
    local view = require("diffview.lib").get_current_view()
    assert((view ~= nil) == native)
    local right = view and view.cur_layout.b.id or api.nvim_get_current_win()
    local left = assert(require("config.diff_view").pair(right))
    assert(vim.wo[left].scrollbind and vim.wo[right].scrollbind)
    local function lines(win)
      return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
    end
    assert(vim.deep_equal(lines(left), content), "wrong baseline for " .. file)
    assert(vim.deep_equal(lines(right), missing and { "" } or fn.readfile(file)), "wrong working copy for " .. file)
    for _, buf in ipairs(fn.getbufinfo({ buflisted = 1 })) do
      assert(buf.name ~= "", "opening the explorer diff added an unnamed buffer")
    end
    assert(vim.t.changes_position.workspace and vim.t.changes_position.file == file)
    if view then
      vim.cmd.DiffviewClose()
    else
      vim.cmd.tabclose()
    end
    assert(vim.wait(2000, function()
      return origin == api.nvim_get_current_tabpage() and not picker.closed
    end))
  end

  rows()
  open(modified, original, true)
  key("\\=")
  local working = { [modified] = " M", [staged] = "A ", [new] = "??" }
  files(working)
  reopen()
  assert(picker.opts.modified, "reopening the explorer lost Changes view")
  files(working)
  base = revision
  picker:find()
  local historical = { [modified] = " M", [staged] = " A", [new] = "??", [clean] = " M", [deleted] = " D" }
  files(historical)
  open(deleted, { "historical line" }, false, true)
  open(staged, { "" }, false)
  open(new, { "" }, false)
  local dir = vim.fs.dirname(deleted)
  select_file(dir)
  key("h")
  assert(rows()[dir] and not rows()[deleted])
  key("l")
  assert(rows()[deleted])
  picker.input:set("old.txt")
  picker:find()
  files({ [deleted] = " D" })
  picker.opts.actions.clear_filter(picker)
  files(historical)
  key("\\=")
  assert(not picker.opts.modified and rows()[clean] and not rows()[deleted])
  reopen()
  assert(not picker.opts.modified, "reopening the explorer lost the full tree view")
  open(clean, { "historical init" }, false)
  rows()
  picker:close()
end

local ok, err = xpcall(run, debug.traceback)
fn.delete(tmp, "rf")
assert(ok, err)
print("Explorer change filters and file diffs verified across Git workspace roots")
