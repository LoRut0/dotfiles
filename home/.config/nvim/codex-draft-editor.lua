-- Runs in a short-lived, config-free Neovim invoked by the Codex prompt editor.
local channel = vim.fn.sockconnect("pipe", vim.env.CODEX_DRAFT_SERVER, { rpc = true })
assert(channel > 0, "Draft Neovim is no longer available")
local path = assert(arg[1], "Missing Codex prompt file")
local function rpc(method, args)
  return vim.rpcrequest(channel, "nvim_exec_lua", "return require('config.codex-draft')." .. method .. "(...)", args)
end
local file = assert(io.open(path, "rb"))
local seed = assert(file:read("*a"))
assert(file:close())
local reply = rpc("exchange", { seed, path })
-- A Neovim already running at deployment still owns its old exchange protocol.
if type(reply) == "table" and reply.text then
  file = assert(io.open(path, "wb"))
  assert(file:write(reply.text))
  assert(file:close())
  rpc("written", { reply.id, path })
end
