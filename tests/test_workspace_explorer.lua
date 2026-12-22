-- Run from the dotfiles root with Snacks and fd installed:
-- nvim --headless -u NONE -i NONE -n -l tests/test_workspace_explorer.lua
local fn = vim.fn
vim.opt.rtp:prepend(fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.opt.rtp:prepend(fn.getcwd() .. "/home/.config/nvim")

local tmp = fn.tempname()
vim.env.XDG_DATA_HOME = tmp .. "/data" -- keep picker history inside the temporary directory
local function make_branch(parent, path)
  local rows = {}
  for name in path:gmatch("[^/]+") do
    parent = parent .. "/" .. name
    rows[#rows + 1] = parent
  end
  fn.mkdir(tmp .. "/" .. parent, "p")
  for _, name in ipairs({ "view.cpp", "view.hpp" }) do
    local file = parent .. "/" .. name
    assert(fn.writefile({}, tmp .. "/" .. file) == 0)
    rows[#rows + 1] = file
  end
  return rows
end

local cart, other = "grocery-cart", "another-service"
local views = cart .. "/src/views"
local shared = { cart, cart .. "/src", views }
local internal = make_branch(views, "internal/v1/cart/update/post")
local lavka = make_branch(views, "lavka/v1/cart/v1/update/post")
local other_branch = make_branch(other, "update/post")

require("snacks").setup(require("plugins.explorer").opts)
local opts = require("config.workspace_explorer").options({
  id = "test",
  folders = { { path = tmp .. "/" .. cart }, { path = tmp .. "/" .. other } },
  collapsed = {},
})
opts.git_status = false
opts.diagnostics = false
opts.pattern = "update/post"
local picker = Snacks.explorer(opts)

local function check_rows(label, groups)
  assert(
    vim.wait(5000, function()
      return not picker:is_active() and not picker.list.paused
    end),
    label .. " timed out"
  )
  local expected = vim.iter(groups):flatten():totable()
  local rows = {}
  for item in picker:iter() do
    rows[#rows + 1] = vim.fs.relpath(tmp, item.file)
  end
  if not vim.deep_equal(rows, expected) then
    error(label .. "\n" .. vim.diff(table.concat(expected, "\n"), table.concat(rows, "\n")))
  end
end

local expanded = { shared, internal, lavka, { other }, other_branch }
check_rows("Expanded search results", expanded)

for item in picker:iter() do
  if item.file == tmp .. "/" .. internal[1] then
    picker.opts.actions.close_filtered(picker, item)
    break
  end
end
check_rows("Collapsed internal branch", { shared, lavka, { other }, other_branch })

picker.opts.actions.clear_filter(picker)
check_rows("Unfiltered workspace", { { cart, cart .. "/src" }, { other, other .. "/update" } })

picker.opts.actions.open_filter(picker)
picker.input:set("update/post")
picker:find()
check_rows("Repeated search", expanded)

-- Each root contains a view.cpp. Clear the query on the one in the second root.
local target = tmp .. "/" .. other .. "/update/post/view.cpp"
for item, index in picker:iter() do
  if item.file == target then
    picker.list:view(index)
    break
  end
end
assert(picker:current().file == target)
picker:action("clear_filter")
assert(
  vim.wait(3000, function()
    local item = picker:current()
    return not picker:is_active()
      and picker.input.filter:is_empty()
      and item
      and item.workspace_root == tmp .. "/" .. other
      and item.file == target
  end),
  "Clearing the filter lost the selection in the second workspace root"
)
picker:close()
print("Workspace Explorer tree order verified")
