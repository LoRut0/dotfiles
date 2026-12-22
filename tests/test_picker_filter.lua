-- Run from dotfiles with nvim --headless -u NONE -i NONE -n -l tests/test_picker_filter.lua
-- Drive an attached UI so Insert-mode mappings and TextChangedI run as they do interactively.
local fn = vim.fn
local tmp = fn.tempname()
fn.mkdir(tmp, "p")
tmp = vim.uv.fs_realpath(tmp)
local child = fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true })
local function rpc(method, ...)
  return vim.rpcrequest(child, method, ...)
end
local function lua(code, ...)
  return rpc("nvim_exec_lua", code, { ... })
end
local function wait(expr)
  -- Snacks schedules cursor restoration just after the finder becomes idle.
  local previous = false
  if
    not vim.wait(4000, function()
      local matches = lua("return not not (" .. expr .. ")")
      local stable = previous and matches
      previous = matches
      return stable
    end, 10)
  then
    error(expr .. "\n" .. lua([[
      return vim.inspect({ view, vim.fn.mode(), p:current_win(), p.input.filter.pattern, current(),
        p.list:count(), vim.api.nvim_exec2("messages", {output=true}).output })
    ]]))
  end
end
local function key(keys, expr)
  rpc("nvim_input", keys)
  wait(expr)
end

local function run()
  local root = tmp .. "/repo"
  for _, dir in ipairs({ "one", "two", "zoo" }) do
    fn.mkdir(root .. "/" .. dir, "p")
    fn.writefile({ "return 42" }, root .. "/" .. dir .. "/price.lua")
  end
  fn.writefile({ "other" }, root .. "/other.txt")
  assert(vim.system({ "git", "init", "-q", root }):wait().code == 0)
  rpc("nvim_ui_attach", 150, 40, { rgb = true })
  lua(
    [[
    root = ...
    vim.opt.rtp:prepend(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
    vim.opt.rtp:prepend(vim.fn.getcwd() .. "/home/.config/nvim")
    vim.env.XDG_DATA_HOME = root .. "/../data"
    require("snacks").setup(require("plugins.explorer").opts)
    scm = require("config.source-control")
    function current()
      local item = p:current()
      return item and vim.fs.relpath(root, item.file)
    end
    function ready(query)
      return p.shown and not p.closed and not p:is_active() and not p.list.paused
        and p.input.filter.pattern == query
    end
    function list(query)
      return ready(query) and p:current_win() == "list" and vim.fn.mode() == "n"
    end
    function input()
      return p:current_win() == "input" and vim.fn.mode() == "i"
    end
    function select_path(path)
      for item, i in p:iter() do
        if item.file == root .. "/" .. path then return p.list:view(i) end
      end
      error(path)
    end
  ]],
    root
  )

  for _, view in ipairs({ "explorer", "tree", "list" }) do
    lua(
      [[
      view = ...
      if view == "explorer" then
        p = Snacks.explorer({ cwd = root, git_status = false, diagnostics = false, watch = false })
      else
        p = scm.open_at(false, "git", root)
      end
    ]],
      view
    )
    wait("list('') and p.list:count() >= 4")
    if view == "list" then
      key("t", "list('') and not p.opts.changes_tree")
    elseif view == "tree" then
      lua([[select_path("two")]])
      key("h", "list('') and current() == 'two' and not p:current().open")
    end
    key("i", "list('') and vim.v.errmsg == ''")
    key("/", "input()")
    key("price<CR>", "list('price') and current() == 'one/price.lua'")
    key("2n", "current() == 'zoo/price.lua'")
    key("n", "current() == 'one/price.lua'")
    key("N", "current() == 'zoo/price.lua'")
    lua("vim.o.wrapscan = false")
    key("n", "current() == 'zoo/price.lua'")
    key("N", "current() == 'two/price.lua'")
    lua("vim.o.wrapscan = true")
    key("<Esc>", "list('') and current() == 'two/price.lua'")
    wait(view == "explorer" and "not p.input.win:valid()" or "p.input.win:valid()")

    -- A failed search restores the original file.
    key("/", "input()")
    key("prce", "ready('prce') and p.list:count() == 0")
    key("<Esc>", "list('') and current() == 'two/price.lua'")
    key("/", "input()")
    key("Price", "ready('Price') and p.list:count() == 0")
    key("<CR>", "list('Price')")
    key("n<Esc>", "list('') and current() == 'two/price.lua'")
    key("/", "input()")
    key("two", "ready('two') and current() == (view == 'list' and 'two/price.lua' or 'two')")
    key("<CR>", "list('two')")
    if view ~= "list" then
      key("h", "list('two') and current() == 'two' and not p:current().open")
      key("l", "list('two') and current() == 'two' and p:current().open")
      key("n", "current() == 'two/price.lua'")
    end
    key("/", "input() and p.input:get() == 'two'")
    key("/price", "ready('two/price') and current() == 'two/price.lua'")
    key("<CR>", "list('two/price') and current() == 'two/price.lua'")
    if view == "tree" then
      key("t", "list('two/price') and not p.opts.changes_tree and current() == 'two/price.lua'")
      key("t", "list('two/price') and p.opts.changes_tree and current() == 'two/price.lua'")
      wait("p.reader and p.reader.rows")
      key("<C-w>l", "p:current_win() == 'preview'")
      key("i", "p:current_win() == 'preview' and vim.v.errmsg == ''")
      key("/return<CR>", "vim.fn.getreg('/') == 'return' and p:current_win() == 'preview'")
      key("<Esc>", "list('two/price')")
    end
    key("<Esc>", "list('') and current() == 'two/price.lua'")
    key("<Esc>", "p.closed")
    assert(lua("return vim.v.errmsg") == "")
  end

  -- Compare with the empty index to exercise the two-pane diff and its
  -- changes overlay without requiring a commit or a native Diffview tab.
  local tree = vim.system({ "git", "-C", root, "write-tree" }, { text = true }):wait()
  assert(tree.code == 0, tree.stderr)
  lua(
    [[
    local base = { hash = ..., label = "empty" }
    require("config.diff_base").get = function() return base end
    p = scm.open_at(false, "git", root)
  ]],
    vim.trim(tree.stdout)
  )
  wait("list('') and p.changes_stats")
  key("t", "list('') and p.opts.changes_tree")
  key("/", "input()")
  key("price<CR>", "list('price') and current() == 'one/price.lua'")
  key("<C-w>l", "p:current_win() == 'preview' and p.reader and p.reader.rows")
  key("C", "p.title:find('Unchecked only', 1, true) and p:current_win() == 'preview'")
  key("c", "ready('price') and current() == 'two/price.lua' and p.reader and p.reader.item == p:current()")
  key("<Esc>", "list('price') and p.list:count() == 4")
  key("<CR>", "p.closed and vim.t.changes_position and vim.t.changes_position.pattern == 'price'")
  lua("p = scm.open(false)")
  wait("list('price') and current() == 'two/price.lua' and p.list:count() == 4")
  key("t", "list('price') and not p.opts.changes_tree and p.list:count() == 2")
  key("c", "list('price') and current() == 'zoo/price.lua'")
  key("c", "list('price') and p.list:count() == 0 and not p.reader")
  key("C", "list('price') and p.list:count() == 3")
  key("q", "p.closed and vim.wo.diff")
  assert(lua("return vim.v.errmsg") == "")
end

local ok, err = xpcall(run, debug.traceback)
fn.jobstop(child)
fn.delete(tmp, "rf")
assert(ok, err)
print("Shared Explorer and changes picker filter keys verified")
