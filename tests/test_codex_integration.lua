-- From the dotfiles root: nvim -u NONE -i NONE -l tests/test_codex_integration.lua [baseline-nvim-dir]
-- Before an edit: baseline=$(mktemp -d) && cp -R home/.config/nvim/lua "$baseline/lua"
local api = vim.api
local script = vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))
local current = vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(script)), "home/.config/nvim")

local function measure(run)
  local start = vim.uv.hrtime()
  run()
  return (vim.uv.hrtime() - start) / 1e6
end

local function screen_replay()
  local Screen = require("config.codex-screen")
  local paint = { "\27[?2026h\27[0m\27[2J" }
  for row = 1, 24 do
    paint[#paint + 1] = ("\27[%d;1H\27[38;2;184;167;140mПривет 界\27[0m"):format(row)
  end
  paint[#paint + 1] = "\27[22;1H\27[44m\27[2K\27[0m\27[?25h\27[?2026l"
  local repaint = table.concat(paint)
  local bytes = "\27]7501;state=blocked:app=codex:kind=question\27\\" .. repaint
  local function replay(chunk)
    local events = {}
    local screen = Screen.new(80, 24, function(state, kind)
      events[#events + 1] = { state, kind }
    end, function(band)
      events[#events + 1] = band or false
    end)
    for i = 1, #bytes, chunk do
      screen:feed(bytes:sub(i, i + chunk - 1))
    end
    assert(screen.pending == "" and not screen.sync)
    assert(vim.deep_equal(events, { { "blocked", "question" }, { first = 22, last = 22, width = 80, height = 24 } }))
    return { screen.x, screen.y, screen.cells }
  end
  local grid = replay(#bytes)
  assert(vim.deep_equal(replay(1), grid), "Fragmented repaint differs from the whole repaint")
  local screen = Screen.new(80, 24)
  screen:feed(repaint)
  return measure(function()
    for _ = 1, 300 do
      screen:feed(repaint)
    end
  end),
    vim.fn.sha256(vim.inspect(grid))
end

local function picker(root)
  local links = require("config.chat_links")
  local buf = api.nvim_create_buf(false, true)
  local lines = {}
  for i = 1, 2400 do
    lines[i] = i % 4 == 0 and ("see lua/config/codex-screen.lua:%d"):format(i % 11 + 1) or "ordinary prose"
  end
  vim.list_extend(lines, { "See (lua/config/", "  codex-viewport.lua:7).", "lua/config/codex-screen.lua:3" })
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  links.attach(buf, root)

  local items
  Snacks = { picker = {
    select = function(found)
      items = found
    end,
  } }
  local stats, stat = 0, vim.uv.fs_stat
  vim.uv.fs_stat = function(...)
    stats = stats + 1
    return stat(...)
  end
  local elapsed = measure(function()
    for _ = 1, 3 do
      links.pick(buf)
    end
  end)
  vim.uv.fs_stat = stat
  assert(items and #items == 12, "Picker lost or duplicated a destination")
  assert(vim.fs.basename(items[1].path) == "codex-screen.lua" and items[1].line == 3)
  assert(vim.fs.basename(items[2].path) == "codex-viewport.lua" and items[2].line == 7)
  api.nvim_buf_delete(buf, { force = true })
  return elapsed, stats, items
end

local function mapping(buf, mode, lhs)
  for _, map in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
    if vim.keycode(map.lhs) == vim.keycode(lhs) then
      return assert(map.callback)
    end
  end
  error("Missing " .. mode .. " mapping for " .. lhs)
end

local function viewport()
  local view = require("config.codex-viewport")
  local editor = api.nvim_get_current_win()
  vim.cmd("botright vnew")
  local term = {
    win = api.nvim_get_current_win(),
    buf = api.nvim_get_current_buf(),
    valid = function()
      return true
    end,
  }
  local lines = {}
  for i = 1, 10000 do
    lines[i] = "history " .. i
  end
  api.nvim_buf_set_lines(term.buf, 0, -1, false, lines)
  local h = api.nvim_win_get_height(term.win)
  local function rendered()
    vim.cmd.redraw()
    local y, x = unpack(api.nvim_win_get_position(term.win))
    local cells = {}
    for row = 1, h do
      for col = 1, api.nvim_win_get_width(term.win) do
        cells[#cells + 1] = vim.fn.screenstring(y + row, x + col)
      end
    end
    return vim.fn.sha256(table.concat(cells, "\n"))
  end
  term.screen = { frame = { width = api.nvim_win_get_width(term.win), height = h, first = h - 3, last = h - 2 } }
  local s = { term = term, chat = term.buf, buf = api.nvim_create_buf(false, true), prompt = true }
  view.attach(s)
  view.resume(s)
  api.nvim_set_current_win(editor)
  local origin = vim.fn.getwininfo(s.reader)[1].topline
  local inspected, text_height = 0, api.nvim_win_text_height
  api.nvim_win_text_height = function(win, opts)
    local size = text_height(win, opts)
    inspected = inspected + (opts.max_height and size.end_row or opts.end_row) - opts.start_row + 1
    return size
  end
  local page = mapping(s.buf, "n", "<PageUp>")
  page()
  assert(vim.wait(1000, function()
    return not s.queued
  end))
  local history_grid = rendered()
  assert(vim.fn.getwininfo(s.reader)[1].topline == origin - h + 1, "Wrong page distance")
  assert(api.nvim_get_current_win() == editor, "Scrolling took focus")
  local page_rows = inspected
  local draft_lines = {}
  for i = 1, 4000 do
    draft_lines[i] = ("draft %d Привет "):format(i):rep(5)
  end
  api.nvim_buf_set_lines(s.buf, 0, -1, false, draft_lines)
  api.nvim_win_set_cursor(s.win, { #draft_lines, 0 })
  -- A detached preview can sit thousands of lines from the draft's real cursor.
  s.anchor = { part = "draft", line = 23, sub = 0 }
  inspected = 0
  view.refresh(s)
  assert(vim.wait(1000, function()
    return not s.queued
  end))
  local preview_grid = rendered()
  assert(vim.fn.getwininfo(s.preview)[1].topline == 23 and api.nvim_win_get_cursor(s.win)[1] == #draft_lines)
  assert(api.nvim_get_current_win() == editor, "Preview took focus")
  api.nvim_win_text_height = text_height
  -- Shrink the host while the terminal still reports its previous frame.
  local width = api.nvim_win_get_width(term.win)
  api.nvim_win_set_width(term.win, math.floor(width / 2))
  api.nvim_exec_autocmds("WinResized", {})
  assert(vim.wait(1000, function() return not s.queued end))
  for name in pairs(s.geometry) do
    local win = s[name]
    local outer_width = api.nvim_win_get_width(win) + (api.nvim_win_get_buf(win) == s.buf and 1 or 0)
    assert(outer_width <= api.nvim_win_get_width(term.win), name .. " overlaps the neighbouring editor")
  end
  assert(s.awaiting_frame and api.nvim_get_current_win() == editor)
  term.screen.frame.width = api.nvim_win_get_width(term.win)
  view.refresh(s)
  assert(vim.wait(1000, function() return not s.queued end))
  assert(not s.awaiting_frame and api.nvim_win_get_width(s.reader) == term.screen.frame.width)
  view.close(s)
  api.nvim_win_close(term.win, true)
  api.nvim_buf_delete(term.buf, { force = true })
  api.nvim_buf_delete(s.buf, { force = true })
  return page_rows, inspected, { history_grid, preview_grid }
end

local function draft_exchange()
  local draft = require("config.codex-draft")
  -- Exercise the real key callbacks and conflict checks without opening an external editor.
  local term = {
    buf = api.nvim_create_buf(false, true),
    screen = { pending = "" },
    valid = function()
      return false
    end,
  }
  draft.attach(term)
  term.on_frame({ width = 80, height = 24, first = 20, last = 20 })
  local buf = vim.fn.bufnr("codex-draft://" .. term.buf)
  assert(buf > 0, "Draft buffer missing")
  local send = mapping(buf, "n", "<CR>")
  local read = mapping(term.buf, "t", "<C-e>")
  local requests, chan_send = 0, api.nvim_chan_send
  api.nvim_chan_send = function(_, bytes)
    assert(bytes == string.char(5))
    requests = requests + 1
  end
  local seed = "first" .. string.rep(" ", 4096) .. "second Привет\t\n"
  local reads, get_lines = 0, api.nvim_buf_get_lines
  api.nvim_buf_get_lines = function(b, first, last, strict)
    if b == buf and first == 0 and last == -1 then
      reads = reads + 1
    end
    return get_lines(b, first, last, strict)
  end
  local elapsed = measure(function()
    for _ = 1, 5 do
      read()
      assert(draft.exchange(seed) == false)
    end
  end)
  api.nvim_buf_get_lines = get_lines
  assert(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") == seed, "Draft bytes changed")
  read()
  -- The CLI returns the same prompt with trailing whitespace trimmed. An edited local draft must survive.
  api.nvim_buf_set_lines(buf, 0, -1, false, { "local edit" })
  local conflict, select = false, vim.ui.select
  vim.ui.select = function()
    conflict = true
  end
  assert(draft.exchange(seed:match("^(.*%S)")) == false)
  local drained = false
  vim.schedule(function()
    drained = true
  end)
  assert(vim.wait(1000, function()
    return drained
  end))
  vim.ui.select = select
  assert(not conflict, "False conflict after trimming trailing whitespace")
  assert(api.nvim_buf_get_lines(buf, 0, -1, false)[1] == "local edit")

  send()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "changed after Enter" })
  assert(draft.exchange(seed) == false, "Submitted a stale draft")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "   ", "\t" })
  send()
  api.nvim_chan_send = chan_send
  assert(requests == 7, "Wrong number of editor requests")
  return elapsed, reads
end

-- Run each version in a fresh process so module caches, windows and autocmds cannot leak between versions.
if arg[1] == "--sample" then
  local root = assert(arg[2])
  for _, name in ipairs({ "codex-screen", "codex-draft", "codex-viewport", "codex-window", "chat_links" }) do
    assert(vim.uv.fs_stat(root .. "/lua/config/" .. name .. ".lua"), "Missing " .. name .. " in " .. root)
  end
  vim.opt.runtimepath:prepend(root)
  -- Both versions resolve exactly the same files on disk.
  package.loaded["config.workspace"] = {
    roots = function()
      return {}
    end,
  }
  package.loaded["config.arcadia"] = {
    find_root = function()
      return current
    end,
  }
  local screen_ms, cells = screen_replay()
  local picker_ms, stats, links = picker(current)
  local inspected, preview, views = viewport()
  local draft_ms, reads = draft_exchange()
  assert(vim.v.errmsg == "", vim.v.errmsg)
  io.write(vim.json.encode({
    screen_ms = screen_ms,
    picker_ms = picker_ms,
    draft_ms = draft_ms,
    draft_reads = reads,
    stats = stats,
    rows = inspected,
    preview_rows = preview,
    output = { cells = cells, links = links, views = views },
  }))
  return
end

local function setup_terminal()
  Snacks = {
    win = function(opts)
      local term = {
        buf = api.nvim_create_buf(false, true),
        win = api.nvim_get_current_win(),
        on = function() end,
        valid = function()
          return true
        end,
        buf_valid = function(self)
          return api.nvim_buf_is_valid(self.buf)
        end,
        show = function(self)
          api.nvim_win_set_buf(self.win, self.buf)
          return self
        end,
      }
      opts.on_buf(term)
      return term
    end,
  }
end

-- The child prints every reply it actually receives, including duplicates.
local function terminal_colors()
  vim.opt.runtimepath:prepend(current)
  vim.o.background = "dark"
  api.nvim_set_hl(0, "NormalFloat", { bg = "#3c3836" })
  local cmd = {
    "sh",
    "-c",
    [=[
    stty raw -echo
    printf '\033]10;?\007\033]11;?\033\\\033]777;probe-end\007'
    IFS= read -r replies
    printf '<%s>' "$replies" | cat -v
  ]=],
  }
  api.nvim_create_autocmd("TermRequest", {
    callback = function(ev)
      if ev.data.sequence == "\27]777;probe-end" then
        api.nvim_chan_send(vim.bo[ev.buf].channel, "\n")
      end
    end,
  })
  local function check(buf, background)
    local replies
    assert(
      vim.wait(2000, function()
        replies = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false)):match("<(.-)>")
        return replies ~= nil
      end),
      "Timed out waiting for OSC replies"
    )
    assert(replies == "^[]10;rgb:ffff/ffff/ffff^G^[]11;rgb:" .. background .. "^[\\", replies)
  end
  local function open()
    return require("config.codex-terminal").open(cmd, { win = {} })
  end
  local first = open()
  assert(open() == first, "Codex terminal was not reused")
  check(first.buf, "3c3c/3838/3636")
  package.loaded["config.codex-terminal"] = nil
  check(open().buf, "3c3c/3838/3636")

  vim.cmd.enew()
  vim.fn.jobstart(cmd, { term = true })
  check(api.nvim_get_current_buf(), "0000/0000/0000")
  api.nvim_set_hl(0, "NormalFloat", {})
  package.loaded["config.codex-terminal"] = nil
  check(open().buf, "0000/0000/0000")
end

local function zellij_attention()
  local send, zellij = api.nvim_ui_send, vim.env.ZELLIJ
  local sent = {}
  api.nvim_ui_send = function(data)
    sent[#sent + 1] = data
  end
  local function osc(payload)
    return "\27]7501;" .. payload .. "\27\\"
  end
  local clear = osc("state=clear")
  local expected = {
    osc("state=idle:app=codex"),
    osc("state=working:app=codex"),
    osc("state=blocked:app=codex:kind=permission:id=startup/trust"),
    osc("state=clear:id=startup/trust"),
    osc("state=blocked:app=codex:kind=question"),
    clear,
    osc("state=error:app=codex"),
    osc("state=done:app=codex"),
  }
  local ignored = osc("state=working:app=other") .. osc("state=working:app=codex:msg=private") .. "\27]9;ignore\7"
  local function run(in_zellij)
    vim.env.ZELLIJ = in_zellij
    package.loaded["config.codex-terminal"] = nil
    local term = require("config.codex-terminal").open({
      "sh",
      "-c",
      [=[
        IFS= read -r line
        printf '%s' "$1"
        IFS= read -r line
      ]=],
      "probe",
      table.concat(expected) .. ignored,
    }, { win = {} })
    local channel = vim.bo[term.buf].channel
    vim.cmd.enew()
    api.nvim_chan_send(channel, "\n")
    if in_zellij then
      assert(
        vim.wait(1000, function()
          return #sent >= #expected
        end),
        "Missing Zellij reports while hidden"
      )
      assert(vim.deep_equal(sent, expected), vim.inspect(sent))
    end
    api.nvim_chan_send(channel, "\n")
    assert(vim.fn.jobwait({ channel }, 2000)[1] == 0)
    local after_exit = in_zellij and vim.list_extend(vim.list_slice(expected), { clear }) or {}
    assert(vim.deep_equal(sent, after_exit), vim.inspect(sent))
  end
  run(nil)
  run("0")
  api.nvim_ui_send, vim.env.ZELLIJ = send, zellij
end

local function sample(root)
  local result = vim.system({ vim.v.progpath, "-u", "NONE", "-i", "NONE", "-l", script, "--sample", root }):wait()
  assert(result.code == 0, result.stderr)
  return vim.json.decode(result.stdout)
end

local function empty_composer()
  local screen = require("config.codex-screen").new(32, 8)
  local function paint(text, col)
    local bytes = "\27[?2026h\27[5;1H\27[39;48;2;83;79;78m\27[2K\27[6;1H\27[2K\27[7;1H\27[2K"
      .. "\27[6;1H\27[1m›\27[22m "
      .. text
      .. "\27[0m\27[6;"
      .. col
      .. "H\27[?25h\27[?2026l"
    for i = 1, #bytes do
      screen:feed(bytes:sub(i, i))
    end
    return assert(screen.frame).empty
  end
  assert(paint("\27[2mAsk Codex\27[22m", 3))
  assert(not paint("/model", 9))
  assert(not paint("\27[2mHint\27[22m", 4))
  assert(not paint("\27[2m\27[22m/status", 3), "Home on a command looked empty")
  assert(paint("\27[2mПодсказка", 3))
  screen:feed("\27[?2026h\27[39;48;2;83;79;78m\27[2K\27[?2026l")
  assert(not screen.frame.empty, "Erasing a line kept the placeholder")
end

local function draft_focus()
  vim.opt.runtimepath:prepend(current)
  vim.o.number = true
  vim.o.signcolumn = "yes"
  vim.o.statuscolumn = "%l"
  for _, key in ipairs(require("plugins.codex").keys) do
    if key[1] == "<leader>ai" then
      vim.keymap.set(key.mode, key[1], key[2])
    end
  end
  local editor = api.nvim_get_current_win()
  vim.cmd.vnew()
  local term = {
    win = api.nvim_get_current_win(),
    buf = api.nvim_get_current_buf(),
    valid = function(self)
      return api.nvim_win_is_valid(self.win)
    end,
    on_current_tab = function(self)
      return api.nvim_win_get_tabpage(self.win) == api.nvim_get_current_tabpage()
    end,
    focus = function(self)
      api.nvim_set_current_win(self.win)
    end,
  }
  local job = vim.fn.jobstart({ "cat" }, { term = true })
  local h = api.nvim_win_get_height(term.win)
  term.screen =
    { pending = "", frame = { width = api.nvim_win_get_width(term.win), height = h, first = h - 3, last = h - 2 } }
  local draft = require("config.codex-draft")
  draft.attach(term)
  term.on_frame(term.screen.frame)
  local buf = vim.fn.bufnr("codex-draft://" .. term.buf)
  assert(vim.wait(1000, function()
    return api.nvim_get_current_buf() == buf
  end))

  -- Queue the next character with the shortcut so a late mode switch cannot swallow it.
  local function press(keys)
    api.nvim_feedkeys(vim.keycode(keys), "mtx", false)
  end
  api.nvim_set_current_win(editor)
  press([[i\aidraft<Esc>]])
  assert(api.nvim_get_current_buf() == buf and api.nvim_get_current_line() == "draft")
  api.nvim_win_set_cursor(0, { 1, 2 })
  press([[\aiX<Esc>]])
  assert(api.nvim_get_current_line() == "drXaft", "Focusing the draft moved the editing cursor")
  press([[i\ai<Esc>]])
  assert(
    api.nvim_get_current_line() == [[dr\aiXaft]],
    "Insert-mode shortcut changed draft text: " .. api.nvim_get_current_line()
  )
  vim.cmd.tabnew()
  vim.cmd.edit(vim.fs.joinpath(current, "init.lua"))
  assert(vim.wo.number and vim.wo.signcolumn == "yes" and vim.wo.statuscolumn == "%l", "New tab lost editor columns")
  assert(vim.wo.winhighlight == "", "New tab inherited Codex highlights")
  vim.cmd.tabclose()
  assert(api.nvim_get_current_buf() == buf and not vim.wo.number and vim.wo.winhighlight:find("Normal:CodexPrompt"))
  api.nvim_set_current_win(editor)
  vim.fn.jobstop(job)
  api.nvim_win_close(term.win, true)
end

local baseline = arg[1] and vim.fs.abspath(arg[1])
local samples, references = {}, {}
for i = 1, baseline and 5 or 1 do
  if baseline and i % 2 == 1 then
    references[i] = sample(baseline)
  end
  samples[i] = sample(current)
  if baseline and i % 2 == 0 then
    references[i] = sample(baseline)
  end
end

local function median(group, key)
  local values = {}
  for i, record in ipairs(group) do
    values[i] = record[key]
  end
  table.sort(values)
  return values[math.ceil(#values / 2)]
end

if baseline then
  for i, record in ipairs(samples) do
    assert(
      vim.deep_equal(record.output, references[i].output),
      "Screen, picker destinations or rendered viewport changed"
    )
  end
end

for _, key in ipairs({ "screen_ms", "picker_ms", "draft_ms", "draft_reads", "stats", "rows", "preview_rows" }) do
  local value = median(samples, key)
  if baseline then
    local previous = median(references, key)
    print(("%s  %.2f -> %.2f"):format(key, previous, value))
    -- Deterministic work counters cannot grow. Give wall-clock timings headroom for scheduling noise.
    local limit = key:match("_ms$") and math.max(previous * 1.25, previous + 2) or previous
    assert(value <= limit, key .. " regressed")
  else
    print(("%s  %.2f"):format(key, value))
  end
end
assert(samples[1].stats < 60, "Repeated links probed the filesystem more than once per path per scan")
assert(samples[1].rows < 1000, "One page scroll walked distant history")
assert(samples[1].preview_rows < 2000, "Preview redraw walked the gap to the cursor")
assert(samples[1].draft_reads <= 5, "Draft exchange reread the buffer")
draft_focus()
empty_composer()
setup_terminal()
terminal_colors()
zellij_attention()
print("Codex integration checks passed")
