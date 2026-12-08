-- Run from the dotfiles root: nvim --headless -u NONE -i NONE -n -l tests/test_change_stats.lua
local api, fn = vim.api, vim.fn
local repo, tmp = fn.getcwd(), fn.tempname()
fn.mkdir(tmp, "p")
tmp = assert(vim.uv.fs_realpath(tmp))
vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.opt.rtp:prepend(repo .. "/home/.config/nvim")
vim.o.columns, vim.o.lines = 160, 40
vim.env.XDG_DATA_HOME = tmp .. "/data"
require("snacks").setup({ picker = {} })

local function git(cwd, ...)
  local ret = vim.system({ "git", ... }, { cwd = cwd, text = true }):wait()
  assert(ret.code == 0, ret.stderr)
  return vim.trim(ret.stdout)
end

local function write(file, text)
  local f = assert(io.open(file, "wb"))
  assert(f:write(text))
  assert(f:close())
end

local function counter(mark)
  if mark.virt_text_pos == "right_align" then
    local parts = vim.tbl_map(function(chunk)
      return chunk[1]
    end, mark.virt_text)
    return vim.trim(table.concat(parts))
  end
end

local function run()
  local root, other = tmp .. "/repo", tmp .. "/unborn"
  git(tmp, "clone", "--quiet", "--local", repo, root)
  git(tmp, "init", "--quiet", other)
  write(other .. "/new", "staged")
  git(other, "add", "new")
  write(other .. "/new", "working\n\nlast")

  local nested = root .. "/folder with spaces"
  fn.mkdir(nested, "p")
  local tracked, cancelled, deleted =
    root .. "/README.md", root .. "/.gitignore", root .. "/home/.config/nvim/stylua.toml"
  local original, ignore, removed = fn.readfile(tracked), fn.readfile(cancelled), #fn.readfile(deleted)
  local staged = nested .. "/staged name.txt"
  fn.writefile({ "staged version" }, tracked, "a")
  fn.writefile({ "temporary staged rule" }, cancelled, "a")
  write(staged, "first\nsecond")
  write(nested .. "/tracked.bin", "a\0b")
  git(root, "add", "--", "README.md", ".gitignore", "folder with spaces")
  local snapshot = { hash = git(root, "write-tree"), label = "snapshot" }
  fn.writefile(vim.list_extend(original, { "working version", "another line" }), tracked)
  fn.writefile(ignore, cancelled)
  assert(fn.delete(deleted) == 0)
  local new = nested .. "/untracked [file].txt"
  write(new, "first\n\nlast")
  write(nested .. "/empty", "")
  write(nested .. "/untracked.bin", "a\0b")
  assert(vim.uv.fs_symlink("absent", nested .. "/link"))

  local base, picker
  local scm = require("config.source-control")
  require("config.diff_base").get = function(cwd)
    return cwd == root and base or nil
  end
  local function total(added, deleted_count)
    local want = ("+%d −%d"):format(added, deleted_count)
    assert(
      vim.wait(5000, function()
        if not (picker.shown and picker.changes_stats and not picker:is_active()) then
          return false
        end
        for _, mark in ipairs(api.nvim_buf_get_extmarks(picker.input.win.buf, -1, 0, -1, { details = true })) do
          if mark[2] == 0 and counter(mark[4]) == want then
            return true
          end
        end
      end, 10),
      want .. " expected, got " .. vim.inspect(picker.changes_stats)
    )
  end
  local function row(file, want)
    for item in picker:iter() do
      if item.file == file then
        local label, marks = picker.list:format(item)
        assert(label:find(vim.fs.basename(file), 1, true), label)
        for _, mark in ipairs(marks) do
          if counter(mark) == want then
            return
          end
        end
        error(want .. " missing on " .. label)
      end
    end
    error("Missing " .. file)
  end

  picker = scm.open_at(false, "git", root)
  total(8, removed)
  row(tracked, "+2 −0")
  row(staged, "+2 −0")
  row(new, "+3 −0")
  row(deleted, "+0 −" .. removed)
  row(cancelled, "+0 −0")
  row(nested .. "/empty", "+0 −0")
  row(nested .. "/link", "+1 −0")
  row(nested .. "/tracked.bin", "binary")
  row(nested .. "/untracked.bin", "binary")
  picker:action("toggle_tree")
  total(8, removed)
  row(new, "+3 −0")
  picker.input:set("README.md")
  picker:find({ refresh = false })
  total(8, removed)
  assert(picker.list:count() == 1)
  row(tracked, "+2 −0")
  write(new, "single line\n")
  picker:action("refresh_changes")
  total(6, removed)
  picker:close()

  base = snapshot
  picker = scm.open_at(false, "git", root)
  total(4, removed + 2)
  row(tracked, "+2 −1")
  row(cancelled, "+0 −1")
  picker:close()

  require("config.workspace").folders = function()
    return { { path = root }, { path = nested }, { path = other } }
  end
  picker = scm.open(false)
  total(7, removed + 2)
  row(new, "+1 −0")
  row(other .. "/new", "+3 −0")
  picker:close()

  -- Replay Arc's zero-context SVN output without requiring an Arc mount.
  local bin = tmp .. "/bin"
  fn.mkdir(bin, "p")
  write(
    bin .. "/arc",
    [=[#!/bin/sh
[ "$*" = "diff --svn --no-color -U 0 --relative=. base -- ." ] || exit 1
cat <<'PATCH'
Index: dir/two words
===================================================================
--- dir/two words	(rev 1)
+++ dir/two words	(working copy)
@@ -3,0 +4,2 @@
+Index: not a path
+++ not a header
@@ -9 +11 @@ function
--- not a header
+replacement
Index: gone
===================================================================
--- gone	(rev 1)
+++ gone	(nonexistent)
@@ -1,2 +0,0 @@
-one
-two
\ No newline at end of file
Index: image.png
===================================================================
(bin)
PATCH
]=]
  )
  assert(vim.uv.fs_chmod(bin .. "/arc", 493))
  vim.env.PATH = bin .. ":" .. vim.env.PATH
  local files = vim.tbl_map(function(path)
    return { file = tmp .. "/" .. path, path = path, text = path, status = " M" }
  end, { "dir/two words", "gone", "image.png" })
  picker = require("config.changes_picker").open({
    cwd = tmp,
    title = "Arc changes",
    review_vcs = "arc",
    review_base = "base",
    finder = function()
      return files
    end,
    preview = function() end,
    confirm = function() end,
  })
  total(3, 3)
  row(files[1].file, "+3 −1")
  row(files[2].file, "+0 −2")
  row(files[3].file, "binary")
  picker:close()
  print("Git and Arc change counters verified in both picker views, filtered results and overlapping workspaces")
end

local ok, err = xpcall(run, debug.traceback)
fn.delete(tmp, "rf")
assert(ok, err)
