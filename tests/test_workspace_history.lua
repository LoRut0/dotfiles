-- From dotfiles: nvim --headless -u NONE -i NONE -n -l tests/test_workspace_history.lua
local fn = vim.fn
local tmp, repo = fn.tempname(), fn.getcwd()
fn.mkdir(tmp, "p")
tmp = vim.uv.fs_realpath(tmp)
vim.env.XDG_STATE_HOME = tmp .. "/state"
vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.opt.rtp:prepend(repo .. "/home/.config/nvim")
vim.env.XDG_DATA_HOME = tmp .. "/data"
vim.o.columns, vim.o.lines = 150, 40
require("snacks").setup({ picker = {} })
local history = require("config.workspace_history")
local w = require("config.workspace")
w.setup()
local function git(...)
  local r = vim.system({ "git", ... }, { cwd = tmp, text = true }):wait()
  assert(r.code == 0, r.stderr)
  return vim.trim(r.stdout)
end

local function run()
  local keys = { { key = "s" }, { key = "q" } }
  require("plugins.workspaces").opts(nil, { dashboard = { preset = { keys = keys } } })
  assert(keys[2].key == "w" and keys[2].action == ":WList")
  for _, cmd in ipairs({ "WAdd", "WOpen", "WSave", "WRemove", "WClose", "WList" }) do
    assert(fn.exists(":" .. cmd) == 2)
  end
  git("clone", "-q", "--local", repo, "checkout")
  local root, other = tmp .. "/checkout", tmp .. "/folder two"
  fn.mkdir(other)
  vim.cmd.cd(fn.fnameescape(root))
  vim.cmd.WAdd(fn.fnameescape(other))
  local key = w.key()
  assert(#history.list() == 1 and #history.list()[1].folders == 2)
  vim.cmd.WClose()
  assert(not w.key())
  w.change("set", { root, other })
  assert(key == w.key())
  vim.cmd.WRemove(fn.fnameescape(other))
  assert(#history.list()[1].folders == 1)
  vim.cmd.WSave(fn.fnameescape(tmp .. "/external"))
  local external = tmp .. "/external.code-workspace"
  vim.cmd.WClose()
  vim.cmd.WOpen(fn.fnameescape(external))
  assert(#history.list() == 1 and history.list()[1].path == external)
  assert(#fn.getcompletion("WAdd " .. tmp .. "/chec", "cmdline") > 0)
  vim.cmd.WClose()
  local path = root .. "/README.md"
  fn.writefile({ "review version" }, path)
  fn.writefile({ "other version" }, root .. "/.gitignore")
  w.change("set", { root })
  local id = w.key()
  assert(#history.list() == 2 and history.list()[1].id == id)
  local function wait(condition)
    assert(vim.wait(6000, condition, 10), vim.api.nvim_exec2("messages", { output = true }).output)
  end
  local p = require("config.source-control").open(false)
  local function settled()
    return p.shown and p.changes_files and not p:is_active() and p.changes_review.pending == 0
  end
  wait(settled)
  assert(#p.changes_files == 2)
  local function mark(pathname)
    for item, i in p:iter() do
      if item.file == pathname then
        p.list:view(i)
        p:action("toggle_reviewed")
        wait(settled)
        return
      end
    end
    error("Missing " .. pathname)
  end
  mark(path)
  mark(root .. "/.gitignore")
  assert(history.list()[1].progress.done == 2)
  p:close()
  vim.cmd.WClose()
  local select = history.pick()
  wait(function()
    return select.shown and not select:is_active()
  end)
  assert(select:current().entry.id == id)
  select:action("confirm")
  wait(function()
    for _, picker in ipairs(Snacks.picker.get()) do
      if picker.opts.workspace_key == id then
        p = picker
        return settled()
      end
    end
  end)
  assert(p.changes_review:count() == 2)
  p:action("toggle_unchecked")
  wait(function()
    return p.list:count() == 0
  end)
  fn.writefile({ "review VERSION" }, path)
  vim.api.nvim_exec_autocmds("FocusGained", {})
  wait(function()
    return settled() and p.changes_review:count() == 1 and p.list:count() > 0
  end)
  assert(p.changes_review:count({ file = path }) == 0)
  p:close()
  local head = git("-C", root, "rev-parse", "HEAD")
  require("config.diff_base").pin(root, head)
  assert(history.list()[1].bases[root].hash == head)
  vim.cmd.WClose()
  require("config.diff_base").pin(root, nil)
  p = w.restore(history.list()[1])
  wait(settled)
  assert(require("config.diff_base").get(root).hash == head)
  assert(p.changes_review:count() == 0)
  p:close()
  -- Exercise the async merge-base refresh, including replacement of the
  -- previous revision without an explicit manual base change.
  local bases = require("config.diff_base")
  local dynamic = { target = "HEAD", label = "HEAD", hash = string.rep("a", 40) }
  bases.restore("git", root, dynamic)
  p = require("config.source-control").open(false)
  wait(settled)
  assert(dynamic.hash == head and history.list()[1].bases[root].target == "HEAD")
  p:close()
  history.forget(id)
  assert(#history.list() == 1 and fn.filereadable(external) == 1)
  local records = vim.env.XDG_STATE_HOME .. "/nvim-control/reviews"
  fn.mkdir(records, "p")
  fn.writefile({
    vim.json.encode({
      name = "pr-10-i2",
      pr = 10,
      iteration = 2,
      root = tmp .. "/missing",
      base = head,
      merge = head,
      folders = {
        "src",
      },
    }),
  }, records .. "/pr-10-i2.json")
  local pr = assert(vim.iter(history.list()):find(function(e)
    return e.id == "pr-10-i2"
  end))
  assert(pr.missing and pr.title == "PR #10 · iteration 2")
  history.forget(pr.id)
  assert(#history.list() == 1 and fn.filereadable(records .. "/pr-10-i2.json") == 1)
end

local ok, err = xpcall(run, debug.traceback)
vim.cmd.cd(fn.fnameescape(repo))
fn.delete(tmp, "rf")
assert(ok, err)
print("Workspace history, commands, picker restore and review refresh verified")
