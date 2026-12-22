local M = {}
local api = vim.api
local viewport = require("config.codex-viewport")
local session
local retained
local serial = 0

local function contents(s)
  return table.concat(api.nvim_buf_get_lines(s.buf, 0, -1, false), "\n")
end

local whitespace = {}
for char in (" \t\n\v\f\r"):gmatch(".") do
  whitespace[char:byte()] = true
end

local function trim_end(text)
  -- Walk only the suffix. An unanchored %s+$ retries at every space in pasted text.
  local last = #text
  while last > 0 and whitespace[text:byte(last)] do
    last = last - 1
  end
  return text:sub(1, last)
end

local function replace(s, text, current)
  if (current or contents(s)) ~= text then
    api.nvim_buf_set_lines(s.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  end
end

local function visible(s)
  return s.win and api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win) == s.buf
end

local function composite(s)
  return s.prompt and not s.controls
end

-- A fragmented control sequence can still turn the current composer into a dialog.
local function settled(s)
  local screen = s.term.screen
  return screen and not screen.sync and screen.pending == ""
end

local function hide(s)
  if visible(s) then
    s.cursor = api.nvim_win_get_cursor(s.win)
    if api.nvim_get_current_win() == s.win then
      s.insert = api.nvim_get_mode().mode:sub(1, 1) == "i"
    end
  end
  viewport.close(s)
end

local function show(s, focus)
  if not s.term:valid() or not composite(s) then
    return
  end
  if not visible(s) then
    viewport.resume(s)
  else
    viewport.refresh(s)
  end
  if not focus then
    return
  end
  local win = s.win
  local function resume_mode()
    if session ~= s or not composite(s) or not visible(s) or api.nvim_get_current_win() ~= win then
      return
    end
    if s.insert then
      local pos = s.cursor
      local line = pos and api.nvim_buf_get_lines(s.buf, pos[1] - 1, pos[1], false)[1]
      local at_end = line and pos[2] >= #line
      vim.cmd.startinsert({ bang = at_end or false })
    else
      vim.cmd.stopinsert()
    end
  end
  if api.nvim_get_mode().mode == "t" then
    api.nvim_create_autocmd("TermLeave", {
      once = true,
      callback = function()
        vim.schedule(resume_mode)
      end,
    })
    api.nvim_set_current_win(win)
  else
    api.nvim_set_current_win(win)
    resume_mode()
  end
end

local function focus_terminal(s)
  s.term:focus()
  vim.cmd.startinsert()
end

local request
local function layout(s, focus)
  if session ~= s or not s.term:valid() then
    return
  end
  if s.prompt and not s.handoff and not s.editor_frame and settled(s) then
    if s.return_to_draft then
      -- Manual switches can bring native edits back after a dialog.
      s.return_to_draft, s.controls = nil, false
      request(s, "read", true)
    elseif s.controls == "slash" and s.band and s.band.empty then
      -- Both inputs are empty. Avoid opening the external editor, which
      -- would flush keys typed immediately after the command.
      s.controls, s.insert = false, true
    end
  end
  local current = api.nvim_get_current_win()
  local native = not composite(s)
  if s.layout_win ~= s.term.win or s.native ~= native then
    api.nvim_win_set_config(s.term.win, { focusable = native, mouse = native })
    s.layout_win, s.native = s.term.win, native
  end
  if native then
    local from_draft = current == s.win
    if visible(s) then
      hide(s)
    end
    if focus or from_draft then
      focus_terminal(s)
    end
  else
    show(s, focus or current == s.term.win)
  end
end

local function update(s)
  if s.queued_layout then
    return
  end
  s.queued_layout = true
  vim.schedule(function()
    s.queued_layout = false
    layout(s, false)
  end)
end

local function status(s, state, kind)
  if state == "clear" then
    -- Codex relinquished the terminal to an external process.
    s.handoff, s.editor_frame = true, nil
    if s.pending then
      s.pending.repainted = false
    end
    return
  end
  if state == "blocked" then
    if not s.notified then
      local current = api.nvim_get_current_win()
      if not s.term:valid() or (current ~= s.win and current ~= s.term.win) then
        s.notified = true
        vim.schedule(function()
          if session == s and s.blocked then
            vim.notify([[Codex is waiting for a response. Use \ac to focus it or \ax to open the panel.]])
          end
        end)
      end
    end
    s.blocked = kind or true
    s.prompt, s.pending, s.editor_frame = false, nil, nil
    serial = serial + 1
    update(s)
  elseif state == "idle" or state == "working" or state == "done" or state == "error" then
    s.blocked = nil
  else
    return
  end
  if s.handoff and s.prompt and s.term.screen.frame then
    update(s)
  end
  s.handoff = false
end

local function frame(s, band)
  if s.blocked then
    return
  end
  if s.handoff then
    -- The resume status can follow the repaint. Only the CLI can release
    -- its prompt file, so an editor frame alone cannot authorize F12.
    local pending = s.pending
    if pending and pending.returning and not vim.uv.fs_stat(pending.path) then
      pending.repainted = band ~= nil
    end
    return
  end
  if not band and s.pending and not s.pending.returning then
    -- The KeepScreen editor handoff paints a cursorless frame *before* OSC
    -- clear, possibly in a different PTY chunk. Its request has a deadline.
    s.editor_frame = true
    return
  end
  local had_prompt, after_editor = s.prompt, s.editor_frame
  -- Ignore any idle repaints still in flight when the slash was typed.
  if s.controls == "opening-slash" and not (band and band.empty) then
    s.controls = "slash"
  end
  s.editor_frame = nil
  s.prompt = band ~= nil
  if s.prompt then
    s.notified = false
    if s.pending and s.pending.returning then
      s.pending.repainted = true
    end
  else
    s.pending = nil
  end

  -- Buffer edits already queue a viewport draw. A completed frame also
  -- matters when it moves the composer or releases a draw held during sync.
  if
    had_prompt ~= s.prompt
    or (s.controls == "slash" and band and band.empty)
    or (s.prompt and s.return_to_draft)
    or (composite(s) and not visible(s) and s.term:valid())
  then
    update(s)
  elseif composite(s) and (after_editor or s.awaiting_frame or not vim.deep_equal(band, s.band)) then
    viewport.refresh(s)
  end
  s.band = band
end

request = function(s, action, quiet)
  if not s.prompt or s.handoff or s.editor_frame or not settled(s) then
    return
  end
  if s.pending and (action == "read" or s.pending.action ~= "read") then
    return
  end
  local intent = action == "send" and contents(s) or nil
  if intent and not intent:find("%S") then
    return
  end
  if s.pending then
    s.pending.action, s.pending.intent, s.pending.quiet = action, intent, false
    return
  end
  serial = serial + 1
  local pending = { action = action, quiet = quiet, intent = intent }
  s.pending = pending
  api.nvim_chan_send(vim.bo[s.chat].channel, string.char(5))
  vim.defer_fn(function()
    if s.pending == pending and not pending.returning then
      s.pending = nil
      if s.editor_frame then
        frame(s, nil)
      end
      if not pending.quiet then
        vim.notify("Codex did not open its prompt editor. Close any dialog and retry.")
      end
    end
  end, 3000)
end

local function focus_controls(s, controls)
  s.controls, s.pending, s.return_to_draft = controls or "manual", nil, nil
  layout(s, true)
end

local function finish(s, pending)
  s.pending = nil
  if
    not composite(s)
    or s.handoff
    or not visible(s)
    or api.nvim_get_current_win() ~= s.win
    or contents(s) ~= pending.text
  then
    return
  end
  if pending.action == "apply" then
    focus_controls(s)
  elseif pending.action == "send" then
    api.nvim_chan_send(vim.bo[s.chat].channel, "\27[24~") -- F12, bound to composer.submit
    s.base, s.original = "", ""
    replace(s, "")
    api.nvim_win_set_cursor(s.win, { 1, 0 })
    vim.cmd.startinsert()
  end
end

local function written(s, pending, path)
  local text = pending.text
  s.base, s.original = trim_end(text), text
  -- The CLI flushes keyboard input after its external editor exits. Wait for
  -- it to release the prompt file and repaint before sending or handing the keyboard to the composer.
  pending.returning = true
  pending.path = path
  local deadline = vim.uv.now() + 3000
  local function after_editor()
    if session ~= s or s.pending ~= pending then
      return
    end
    if pending.repainted and not s.handoff and settled(s) and s.term.screen.frame and not vim.uv.fs_stat(path) then
      finish(s, pending)
    elseif vim.uv.now() < deadline then
      vim.defer_fn(after_editor, 15)
    else
      s.pending = nil
      vim.notify([[Draft copied. Use \ac to focus the Codex input.]])
    end
  end
  vim.defer_fn(after_editor, 15)
end

function M.exchange(seed, path)
  local s = session
  if not s or not s.prompt or s.editor_frame or not s.pending or s.pending.returning then
    return false
  end
  local pending = s.pending
  if not settled(s) then
    s.pending = nil
    return false
  end
  local local_text = contents(s)
  if pending.action == "send" and (local_text ~= pending.intent or not local_text:find("%S")) then
    s.pending = nil
    return false
  end
  -- Codex trims trailing whitespace when it takes the prompt back.
  local current = trim_end(seed)
  if current ~= s.base and (local_text ~= s.original or pending.action == "send") and local_text ~= seed then
    s.pending = nil
    local epoch = serial
    vim.schedule(function()
      if session ~= s or not s.prompt or epoch ~= serial then
        return
      end
      vim.ui.select(
        { "Keep editing", "Use Codex text", "Use Neovim draft" },
        { prompt = "Both prompts changed. Which version should the draft use?" },
        function(choice)
          if session ~= s or not s.prompt or epoch ~= serial or not choice or choice == "Keep editing" then
            return
          end
          s.base, s.original = current, seed
          if choice == "Use Codex text" then
            replace(s, seed)
          end
          if s.term:valid() then
            s.controls = false
            layout(s, true)
          end
        end
      )
    end)
    return false
  end
  if local_text == s.original then
    replace(s, seed, local_text)
  end
  s.base, s.original = current, seed
  if pending.action == "read" then
    s.pending = nil
    if not pending.quiet then
      s.controls = false
      if not s.handoff then
        update(s)
      end
    end
    return false
  end
  pending.text = contents(s)
  -- Check and write on the host's event loop. A blocked event cannot arrive
  -- between returning text over RPC and the helper replacing the prompt file.
  local file = assert(io.open(path, "wb"))
  assert(file:write(pending.text))
  assert(file:close())
  written(s, pending, path)
end

local function open_session()
  if not session or not session.term:valid() then
    require("codex").open()
  end
  if session and session.term:valid() then
    return session
  end
end

function M.focus_input()
  local s = open_session()
  if not s then
    return
  end
  if not s.term:on_current_tab() then
    api.nvim_set_current_tabpage(api.nvim_win_get_tabpage(s.term.win))
  end
  if visible(s) then
    s.cursor = api.nvim_win_get_cursor(s.win)
  end
  if s.pending and s.pending.action == "apply" then
    -- Complete the copy requested by \ad while keeping the newly requested focus.
    s.pending.action = "copy"
  end
  s.anchor, s.scroll_steps = nil, nil
  s.insert = true
  s.return_to_draft = s.controls
  layout(s, true)
end

function M.toggle_controls()
  local s = open_session()
  if not s or s.handoff or s.editor_frame then
    return
  end
  if not s.prompt then
    focus_terminal(s)
    return
  end
  if s.controls and api.nvim_get_current_win() == s.term.win then
    s.return_to_draft = true
    layout(s, true)
    return
  end
  focus_controls(s)
end

function M.attach(term)
  local chat = term.buf
  local s =
    { term = term, chat = chat, buf = api.nvim_create_buf(false, true), base = "", original = "", insert = true }
  session = s
  viewport.attach(s)
  term.on_status = function(state, kind)
    status(s, state, kind)
  end
  term.on_frame = function(band)
    frame(s, band)
  end
  term.passthrough = function()
    return not s.prompt or s.handoff or s.editor_frame
  end
  -- In 0.12 directional wincmd can still enter a non-focusable tiled split.
  api.nvim_create_autocmd("WinEnter", {
    buffer = chat,
    callback = function()
      if api.nvim_get_current_win() ~= term.win then
        return
      end
      if not composite(s) then
        vim.schedule(function()
          if session == s and not composite(s) and term:valid() and api.nvim_get_current_win() == term.win then
            vim.cmd.startinsert()
          end
        end)
        return
      end
      if visible(s) then
        api.nvim_set_current_win(s.win)
      else
        -- A user may have closed just the draft window with :q.
        vim.schedule(function()
          if session == s and composite(s) and term:valid() and api.nvim_get_current_win() == term.win then
            show(s, true)
          end
        end)
      end
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    buffer = s.buf,
    callback = function()
      if api.nvim_get_current_win() == s.win then
        s.insert = api.nvim_get_mode().mode:sub(1, 1) == "i"
      end
    end,
  })
  if retained then
    replace(s, retained.text)
    s.cursor = retained.cursor
    retained = nil
  end
  vim.bo[s.buf].bufhidden = "hide"
  vim.bo[s.buf].filetype = "codexdraft"
  vim.bo[s.buf].undofile = false
  api.nvim_buf_set_name(s.buf, "codex-draft://" .. chat)
  vim.keymap.set("i", "/", function()
    if
      composite(s)
      and not s.pending
      and not s.handoff
      and not s.editor_frame
      and settled(s)
      and s.term.screen.frame
      and s.term.screen.frame.empty
      and api.nvim_buf_line_count(s.buf) == 1
      and api.nvim_get_current_line() == ""
    then
      serial = serial + 1 -- Cancel the delayed initial read while using the menu.
      focus_controls(s, "opening-slash")
    end
    -- Prepend to typeahead so fast typing reaches the same input in order.
    api.nvim_feedkeys("/", "in", false)
  end, { buffer = s.buf, nowait = true, desc = "Open Codex commands in an empty draft" })
  vim.keymap.set({ "n", "i" }, "<CR>", function()
    request(s, "send")
  end, { buffer = s.buf, desc = "Send draft through Codex" })
  -- Alacritty's Shift+Return binding emits ESC CR (Alt+Return).
  for _, key in ipairs({ "<S-CR>", "<M-CR>" }) do
    vim.keymap.set({ "n", "i" }, key, "<CR>", { buffer = s.buf, desc = "Native Neovim Enter" })
  end
  -- A complete sequence already in typeahead can outrank a short nowait map.
  -- Shadow those sequences as well as the prefix, only inside this draft.
  local leader = vim.g.mapleader or "\\"
  for _, mode in ipairs({ "i", "x" }) do
    for _, mapping in ipairs(api.nvim_get_keymap(mode)) do
      if vim.startswith(vim.keycode(mapping.lhs), leader) then
        vim.keymap.set(mode, mapping.lhs, mapping.lhs, { buffer = s.buf, nowait = true })
      end
    end
    vim.keymap.set(mode, "<leader>", leader, { buffer = s.buf, nowait = true })
  end
  vim.keymap.set("n", "<leader>ad", function()
    request(s, "apply")
  end, { buffer = s.buf, desc = "Copy draft and focus Codex input" })
  -- Fast input such as /<BS> can be processed in a single CLI repaint.
  -- Allow one redraw interval for an in-flight idle frame to be superseded
  -- by the menu before accepting an empty-to-empty transition.
  local finish_keys = { [vim.keycode("<BS>")] = true, ["\r"] = true, ["\t"] = true, [vim.keycode("<C-u>")] = true }
  require("config.codex-window").attach(chat, term.passthrough, function(key)
    if s.controls == "opening-slash" and finish_keys[key] then
      local epoch, before = serial, s.band
      vim.defer_fn(function()
        if session == s and serial == epoch and s.controls == "opening-slash" then
          s.controls = "slash"
          if s.band ~= before then
            update(s)
          else
            s.band = nil
          end
        end
      end, 50)
    end
  end)
  -- Leave Terminal mode before the focus mapping handles queued typing.
  vim.keymap.set(
    "t",
    "<Plug>(CodexNormalLeader)ai",
    [[<C-\><C-n><leader>ai]],
    { buffer = chat, remap = true, desc = "Focus Codex input" }
  )
  vim.keymap.set("t", "<C-e>", function()
    if term.passthrough() then
      api.nvim_chan_send(vim.bo[chat].channel, string.char(5))
    else
      request(s, "read")
    end
  end, { buffer = chat, desc = "Edit Codex draft" })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = chat,
    once = true,
    callback = function()
      s.pending = nil
      term.on_status, term.on_frame = nil, nil
      if session == s then
        if api.nvim_buf_is_valid(s.buf) then
          retained = { text = contents(s), cursor = visible(s) and api.nvim_win_get_cursor(s.win) or s.cursor }
        end
        session = nil
      end
      vim.schedule(function()
        hide(s)
        if api.nvim_buf_is_valid(s.buf) then
          api.nvim_buf_delete(s.buf, { force = true })
        end
      end)
    end,
  })
  M.restored(term)
  local initial_serial = serial
  vim.defer_fn(function()
    if session == s and visible(s) and serial == initial_serial then
      request(s, "read", true)
    end
  end, 650)
end

function M.before_hide()
  if session then
    session.pending = nil
    if session.editor_frame then
      frame(session, nil)
    end
    hide(session)
  end
end

function M.restored(term)
  local s = session
  if not s or term ~= s.term then
    return
  end
  vim.schedule(function()
    layout(s, true)
  end)
end

function M.watch(term)
  local win = term.win
  api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      local s = session
      if s and s.term == term then
        hide(s)
      end
    end,
  })
end

function M.reference(opts)
  local s = session
  local file = api.nvim_buf_get_name(0)
  if file == "" or vim.bo.buftype ~= "" then
    return
  end
  if not s then
    require("codex").open(opts.fargs[1])
    s = session
    if not s then
      return
    end
  end
  local cwd = vim.b[s.chat].snacks_terminal.cwd
  local ref
  if opts.range > 0 then
    ref = ("%s:%d-%d"):format(file, opts.line1, opts.line2)
  else
    ref = vim.fs.relpath(cwd, file) or file
  end
  if not s.term:valid() then
    s.term:show()
  end
  if s.prompt then
    s.controls = false
    layout(s, true)
  end
  local cursor = visible(s) and api.nvim_win_get_cursor(s.win) or s.cursor or { 1, 0 }
  local row, col = cursor[1] - 1, cursor[2]
  api.nvim_buf_set_text(s.buf, row, col, row, col, { ref .. " " })
  s.cursor = { row + 1, col + #ref + 1 }
  if visible(s) then
    api.nvim_win_set_cursor(s.win, s.cursor)
  end
end
return M
