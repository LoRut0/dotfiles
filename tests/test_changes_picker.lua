-- Run from the dotfiles root with Snacks installed:
-- nvim --headless -u NONE -i NONE -n -l tests/test_changes_picker.lua
local fn = vim.fn
vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")
vim.env.XDG_DATA_HOME = fn.tempname()
vim.o.columns, vim.o.lines = 150, 40
require("snacks").setup({ picker = {} })

local root = fn.tempname()
local files = {
  { "src/models/cart.cpp", " M" },
  { "README.md", "M " },
  { "pkg/testsuite/cart/test fees.py", "??" },
  { "src/configs/cart.cpp", " D" },
  { "src/configs/fees.hpp", "A " },
}
fn.mkdir(root .. "/src/configs", "p")
assert(fn.writefile({ "original" }, root .. "/" .. files[5][1]) == 0)
local reads, opened, diffed = 0, nil, nil
local open = require("config.changes_picker").open
local opts = {
  title = "Changes against trunk",
  cwd = root,
  finder = function()
    reads = reads + 1
    return function(emit)
      for _, entry in ipairs(files) do
        emit({ file = root .. "/" .. entry[1], text = entry[1], path = entry[1], status = entry[2] })
      end
    end
  end,
  preview = function(ctx)
    ctx.preview:set_lines({ ctx.item.path })
  end,
  confirm = function(_, item)
    opened = item
  end,
  open_diff = function(_, item)
    diffed = item
  end,
}
local picker = open(opts)

local function rows()
  assert(vim.wait(3000, function()
    return picker.shown and not picker:is_active()
  end))
  local ret = {}
  for item in picker:iter() do
    ret[#ret + 1] = item.name or item.text
  end
  return ret
end
local function expect(expected)
  local actual = rows()
  assert(vim.deep_equal(actual, expected), vim.inspect(actual))
end
local function select_row(name)
  for item, index in picker:iter() do
    if (item.name or item.text) == name then
      picker.list:view(index)
      return
    end
  end
  error("Missing row: " .. name)
end
local function key(s)
  picker:focus("list")
  fn.feedkeys(vim.keycode(s), "xt")
  rows()
end
local function search(pattern)
  picker.input:set(pattern)
  picker:find({ refresh = false })
end

local function progress(done, total)
  local expected = ("%d/%d reviewed"):format(done, total)
  assert(
    vim.wait(1000, function()
      return picker.title:find(expected, 1, true) ~= nil
    end),
    picker.title
  )
end
local function marker(expected)
  local line = picker.list:format(picker:current())
  local actual = line:match("✓") or line:match("◐")
  assert(actual == expected, line)
end

local flat = vim.tbl_map(function(entry)
  return entry[1]
end, files)
local tree =
  { "pkg/testsuite/cart", "test fees.py", "src", "configs", "cart.cpp", "fees.hpp", "models", "cart.cpp", "README.md" }
expect(tree)
progress(0, 5)
key("t")
expect(flat)
select_row(files[1][1])
key("c")
progress(1, 5)
marker("✓")
key("c")
progress(0, 5)
marker(nil)
key("c")
key("t")
expect(tree)
assert(picker:current().path == files[1][1])
marker("✓")
key("<CR>")
assert(diffed.path == files[1][1] and opened == nil)
diffed = nil
key("d")
key("o")
assert(opened.path == files[1][1] and diffed.status == " M")
select_row("src")
marker("◐")
key("<CR>")
expect({ "pkg/testsuite/cart", "test fees.py", "src", "README.md" })
assert(picker:current().dir and not picker:current().open)
key("d")
assert(diffed.path == files[1][1])
key("c")
progress(3, 5)
marker("✓")
key("c")
progress(0, 5)
marker(nil)

search("configs/cart")
expect({ "src/configs", "cart.cpp" })
assert(picker:current().path == files[4][1], "Select the match inside the compacted directory")
select_row("src/configs")
key("c")
progress(2, 5)
marker("✓")
select_row("cart.cpp")
key("t")
expect({ files[4][1] })
marker("✓")
progress(2, 5)
key("t")
assert(picker:current().path == files[4][1] and picker:current().status == " D")
search("")
expect({ "pkg/testsuite/cart", "test fees.py", "src", "README.md" })
select_row("src")
marker("◐")
key("<CR>")
expect(tree)
select_row("fees.hpp")
marker("✓")
key("C")
local unchecked = { "pkg/testsuite/cart", "test fees.py", "src/models", "cart.cpp", "README.md" }
expect(unchecked)
assert(picker.title:find("Unchecked only [C]", 1, true))
assert(picker:current().path == files[1][1])
progress(2, 5)
key("t")
expect({ flat[1], flat[2], flat[3] })
search("cart.cpp")
expect({ flat[1] })
key("t")
expect({ "src/models", "cart.cpp" })
key("<Esc>")
expect(unchecked)
assert(reads == 1, "Browsing should reuse the current changes")

local function reopen(base, expected)
  picker:close()
  opts.review_base = base
  picker = open(opts)
  expect(expected or tree)
end
reopen("different-base")
progress(0, 5)
reopen("branch")
assert(picker.opts.matcher.fuzzy and picker.opts.win.list.keys.i == "focus_input")
assert(picker.opts.win.input.keys["<CR>"][1] == "confirm")
assert(not picker.opts.win.list.keys.C and not picker.title:find("Unchecked only", 1, true))
reopen(nil, unchecked)
progress(2, 5)
key("C")
expect(tree)
assert(not picker.title:find("Unchecked only", 1, true))
table.insert(files, { "src/configs/new.hpp", "??" })
key("r")
progress(2, 6)
select_row("configs")
marker("◐")
table.remove(files)
files[4][2] = " M"
key("r")
progress(1, 5)
assert(fn.writefile({ "updated contents" }, root .. "/" .. files[5][1]) == 0)
key("r")
progress(0, 5)

-- Checking a folder hides its entire subtree. At the end, wrap to the
-- first unchecked file and keep the picker usable when all are checked.
select_row("src")
key("C")
assert(picker:current().name == "src")
select_row("README.md")
key("c")
assert(picker:current().path == flat[3])
select_row("src")
key("c")
expect({ "pkg/testsuite/cart", "test fees.py" })
assert(picker:current().path == flat[3])
key("c")
expect({})
progress(5, 5)
key("r")
expect({})
files[4][2] = " D"
key("r")
expect({ "src/configs", "cart.cpp" })
progress(4, 5)
key("C")
expect(tree)

files = {}
local before_refresh = reads
key("r")
expect({})
progress(0, 0)
assert(reads == before_refresh + 1, "Refresh must reload the change source")
picker:close()
print("Changes picker views, search, review marks, progress, and refresh verified")
