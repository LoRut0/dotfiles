-- From the dotfiles root: nvim -u NONE -i NONE -l tests/test_diff_base.lua
vim.opt.rtp:prepend(vim.fn.getcwd() .. "/home/.config/nvim")
local root = "/test/checkout"
local base = require("config.diff_base")
local hash = string.rep("a", 40)
package.loaded["config.source-control"] = {
  context = function()
    return "arc", root .. "/taxi"
  end,
}
package.loaded["config.arcadia"] = {
  find_root = function()
    return root
  end,
}
package.loaded["snacks.explorer.git"] = { state = {} }
Snacks = { picker = {
  get = function()
    return {}
  end,
} }

local trunk, pull_result = "r22766133", "r22780994"
local prompts, pulls, resolutions = 0, 0, 0
local reply, message
vim.notify = function(text)
  message = text
end
vim.ui.select = function(items, opts, callback)
  assert(items[1] == "Cancel" and items[2] == "Run arc pull --ff-only trunk")
  assert(opts.prompt:find("checkout"))
  prompts = prompts + 1
  reply = function(index)
    callback(items[index], index)
  end
end

-- Drive scheduled callbacks synchronously without touching any real checkout.
vim.schedule_wrap = function(callback)
  return callback
end
vim.system = function(cmd, opts, callback)
  assert(opts.cwd == root)
  local command = table.concat(cmd, " ")
  local result = { code = 0, stderr = "", stdout = "" }
  if command == "arc describe --svn --first-parent HEAD" then
    result.stdout = "r22777816-6-y" .. hash .. "\n"
  elseif command == "arc describe --svn --first-parent trunk" then
    result.stdout = trunk .. "\n"
  elseif command == "arc pull --ff-only trunk" then
    pulls = pulls + 1
    if pull_result then
      trunk = pull_result
    else
      result.code, result.stderr = 1, "fast-forward failed"
    end
  elseif command == "arc merge-base trunk HEAD" then
    resolutions = resolutions + 1
    result.stdout = hash
  else
    error(command)
  end
  callback(result)
end

base.select(false)
assert(prompts == 1 and pulls == 0 and resolutions == 0 and not base.enabled())
assert(message:find("r22766133") and message:find("r22777816"))
reply(1)
assert(pulls == 0 and not base.enabled())

base.select(false)
local old = reply
base.select(false)
old(2)
assert(pulls == 0, "A superseded prompt ran pull")
reply(2)
assert(pulls == 1 and resolutions == 1 and base.get(root).hash == hash)
base.select(false)
assert(not base.enabled())

trunk = "r22777816"
base.select(false)
assert(base.enabled() and prompts == 3)
base.select(false)

trunk, pull_result = "r22766133", nil
base.select(false)
reply(2)
assert(not base.enabled() and message:find("fast%-forward failed"))
pull_result = trunk
base.select(false)
reply(2)
assert(not base.enabled() and prompts == 5 and resolutions == 2, "Still stale after pull")
trunk = "invalid"
base.select(false)
assert(not base.enabled() and prompts == 5 and resolutions == 2)
print("Arc diff base checks passed")
