-- Transcript, editable prompt, and live footer share one scrolling viewport.
-- The full-size terminal underneath supplies the PTY geometry; its composer is cut out.
local M = {}
local api = vim.api
local bounded_height = vim.fn.has("nvim-0.12") == 1
local function valid(win)
  return win and api.nvim_win_is_valid(win)
end

local prompt_border = { "", "", "", "", "", "", "", { "▏", "CodexPromptAccent" } }

local min_prompt_rows = 3
-- Terminal geometry uses whole cells. Paint the outside half/quarter of the
-- boundary cells in the chat background to give the margins fractional height.
local top_edge = { "▄", "CodexPromptTop" }
local bottom_edge = { "▂", "CodexPromptBottom" }

local function text_width(width, prompt)
  return prompt and math.max(1, width - 1) or width
end

local function place(s, name, buf, row, height)
  local edit = name == "win"
  local prompt = buf == s.buf
  local win = s[name]
  if height == 0 and not valid(win) then
    return
  end
  local cfg = {
    relative = "win",
    win = s.term.win,
    row = row,
    col = 0,
    width = text_width(s.width, prompt),
    height = math.max(1, height),
    hide = height == 0,
    border = prompt and s.width > 1 and prompt_border or "none",
    focusable = edit,
    mouse = true,
    zindex = edit and 35 or name == "backdrop" and (s.anchor and 36 or 30) or 37,
  }
  if valid(win) and vim.deep_equal(cfg, s.geometry[name]) then
    return win
  end
  if valid(win) then
    api.nvim_win_set_config(win, cfg)
  else
    cfg.style = "minimal"
    win = api.nvim_open_win(buf, false, cfg)
    cfg.style = nil
    s[name] = win
    -- Keep the float's styling local to its buffer so :tabnew inherits the editor defaults.
    local wo = vim.wo[win][0]
    wo.winbar, wo.statuscolumn, wo.signcolumn, wo.foldcolumn = "", "", "no", "0"
    wo.number, wo.relativenumber, wo.wrap, wo.smoothscroll = false, false, true, true
    wo.linebreak, wo.breakindent, wo.showbreak, wo.scrolloff = prompt, false, "", 0
    wo.fillchars = "eob: "
    local hl = prompt and "CodexPrompt"
      or name == "top" and "CodexPromptTop"
      or name == "bottom" and "CodexPromptBottom"
      or "NormalFloat"
    wo.winhighlight = ("Normal:%s,NormalFloat:%s,NormalNC:%s"):format(hl, hl, hl)
  end
  s.geometry[name] = cfg
  return win
end

local function rows(win, line)
  return api.nvim_win_text_height(win, { start_row = line - 1, end_row = line - 1 }).all
end

local function display(win, pos)
  local skip = pos.sub * api.nvim_win_get_width(win)
  local col = math.max(0, vim.fn.virtcol2col(win, pos.line, skip + 1) - 1)
  api.nvim_win_call(win, function()
    vim.fn.winrestview({ lnum = pos.line, col = col, topline = pos.line, skipcol = skip, leftcol = 0 })
  end)
end

local function height(win, first, last)
  return last < first and 0 or api.nvim_win_text_height(win, { start_row = first - 1, end_row = last - 1 }).all
end

local function segments(s, travel, cursor_line)
  local screen = s.term.screen
  local frame = screen and not screen.sync and screen.frame
  if not frame or frame.width ~= s.width or frame.height ~= s.height then
    return
  end
  local count = api.nvim_buf_line_count(s.chat)
  local base = count - frame.height
  if base < 0 then
    return
  end
  local last = count
  local tail = api.nvim_buf_get_lines(s.chat, base + frame.last, count, false)
  while last > base + frame.last and not tail[last - base - frame.last]:find("%S") do
    last = last - 1
  end
  -- Each terminal line takes at least one display row. Only the viewport
  -- and the pending wheel travel can be reached from the anchor this draw.
  local chat_end = base + frame.first - 1
  local center = chat_end
  if s.anchor and s.anchor.part == "chat" then
    local mark = api.nvim_buf_get_extmark_by_id(s.chat, s.namespace, s.mark, {})
    if #mark > 0 then
      s.anchor.line = mark[1] + 1
    end
    center = math.min(s.anchor.line, chat_end)
  end
  local margin = s.height + travel
  -- The editable window follows the cursor even while a preview is scrolled
  -- elsewhere. Keep enough draft lines around both positions for this draw.
  local draft_end = api.nvim_buf_line_count(s.buf)
  local preview_line = cursor_line
  if s.anchor then
    if s.anchor.part == "draft" then
      preview_line = math.max(1, math.min(draft_end, s.anchor.line))
    elseif s.anchor.part == "chat" or s.anchor.part == "top" then
      preview_line = 1
    else
      preview_line = draft_end
    end
  end
  local left = math.min(cursor_line, preview_line)
  local right = math.max(cursor_line, preview_line)
  local draft = {
    part = "draft",
    win = s.win,
    first = math.max(1, left - margin),
    last = math.min(draft_end, right + margin),
  }
  -- Detached previews can be thousands of lines from the editing cursor.
  -- Omit the middle only if both flanks cover this draw, including in folds.
  local head_last, tail_first = left + margin, right - margin
  if
    head_last + 1 < tail_first
    and height(s.win, left + 1, head_last) >= margin
    and height(s.win, tail_first, right - 1) >= margin
  then
    draft.head_last, draft.tail_first = head_last, tail_first
    draft.head_rows = height(s.win, draft.first, head_last)
    draft.size = draft.head_rows + height(s.win, tail_first, draft.last)
  end
  local list = {
    {
      part = "chat",
      win = s.term.win,
      first = math.max(1, center - margin),
      last = math.min(chat_end, center + margin),
    },
    { part = "top", size = 1 },
    draft,
    { part = "bottom", size = 1 },
    { part = "footer", win = s.term.win, first = base + frame.last + 1, last = last },
  }
  local offset = 0
  for _, part in ipairs(list) do
    part.size = part.size or height(part.win, part.first, part.last)
    if part.part == "draft" then
      part.size = math.max(min_prompt_rows, part.size)
    end
    part.offset = offset
    offset = offset + part.size
  end
  return list, offset
end

local function height_before(part, line)
  if part.tail_first and line >= part.tail_first then
    return part.head_rows + height(part.win, part.tail_first, line - 1)
  end
  return height(part.win, part.first, line - 1)
end

local function line_at(win, first, last, index)
  if bounded_height then
    local reached = api.nvim_win_text_height(win, { start_row = first - 1, end_row = last - 1, max_height = index + 1 })
    -- Padding below a short prompt belongs to its last buffer line.
    return reached.all <= index and last or math.max(first, reached.end_row + 1)
  end
  -- Older Neovim returns a height without the row that reached it.
  local start = first
  while first < last do
    local mid = math.floor((first + last) / 2)
    if height(win, start, mid) <= index then
      first = mid + 1
    else
      last = mid
    end
  end
  return first
end

local function position(part, index)
  local pos = { line = 1, sub = 0, part = part.part }
  if part.win and part.size > 0 then
    local first, last = part.first, part.last
    if part.tail_first then
      if index < part.head_rows then
        last = part.head_last
      else
        first, index = part.tail_first, index - part.head_rows
      end
    end
    if index == 0 and rows(part.win, first) > 0 then
      pos.line = first
      return pos
    end
    local line = first == last and first or line_at(part.win, first, last, index)
    pos.line = line
    pos.sub = math.min(rows(part.win, line) - 1, index - height(part.win, first, line - 1))
  end
  return pos
end

local function offset_of(parts, pos)
  for _, part in ipairs(parts) do
    if part.part == pos.part then
      if not part.win then
        return part.offset
      end
      local line = math.max(part.first, math.min(part.last, pos.line))
      return part.offset + height_before(part, line) + math.min(pos.sub, rows(part.win, line) - 1)
    end
  end
  return 0
end

local function position_at(parts, offset)
  for _, part in ipairs(parts) do
    if offset < part.offset + part.size then
      return position(part, offset - part.offset)
    end
  end
  return position(parts[#parts], 0)
end

local function slice(part, offset, viewport_height)
  local first = math.max(offset, part.offset)
  local last = math.min(offset + viewport_height, part.offset + part.size)
  return math.max(0, first - offset), math.max(0, last - first), first - part.offset
end

local function draw(s)
  if s.suspended or not s.term:valid() or not valid(s.win) then
    return
  end
  local width = api.nvim_win_get_width(s.term.win)
  if s.anchor and width ~= s.width then
    local prompt = s.anchor.part == "draft"
    s.anchor.sub = math.floor(s.anchor.sub * text_width(s.width, prompt) / text_width(width, prompt))
  end
  if width ~= s.width then
    api.nvim_buf_set_lines(s.top_buf, 0, -1, false, { string.rep(top_edge[1], width) })
    api.nvim_buf_set_lines(s.bottom_buf, 0, -1, false, { string.rep(bottom_edge[1], width) })
  end
  local height = math.max(1, vim.fn.getwininfo(s.term.win)[1].height)
  if width ~= s.width or height ~= s.height then
    s.width, s.height = width, height
    -- The PTY may repaint later. Keep every float inside the split meanwhile.
    for name, cfg in pairs(s.geometry) do
      if valid(s[name]) then
        local row = math.min(cfg.row, height - 1)
        local rows = cfg.hide and 0 or math.min(cfg.height, height - row)
        place(s, name, api.nvim_win_get_buf(s[name]), row, rows)
      end
    end
  end
  if not s.prompt or s.handoff or s.editor_frame then
    return
  end
  local travel = 0
  for _, delta in ipairs(s.scroll_steps or {}) do
    travel = travel + math.abs(delta)
  end
  local cursor = api.nvim_win_get_cursor(s.win)
  local parts, total = segments(s, travel, cursor[1])
  if not parts then
    s.awaiting_frame = true
    return
  end
  s.awaiting_frame = nil
  local draft = parts[3]
  local column = api.nvim_win_call(s.win, function()
    return vim.fn.virtcol(".")
  end)
  local cursor_row = height_before(draft, cursor[1]) + math.floor((column - 1) / text_width(width, true))
  local follow = math.min(math.max(0, total - s.height), draft.offset + cursor_row)
  local edit_row, edit_height, edit_skip = slice(draft, follow, s.height)
  place(s, "win", s.buf, edit_row, edit_height)
  local edit_top = position(draft, edit_skip)
  api.nvim_win_call(s.win, function()
    vim.fn.winrestview({ topline = edit_top.line, skipcol = edit_top.sub * text_width(width, true), leftcol = 0 })
  end)
  local limit = math.max(0, total - s.height)
  local offset = s.anchor and math.min(limit, offset_of(parts, s.anchor)) or follow
  if s.scroll_steps then
    for _, delta in ipairs(s.scroll_steps) do
      offset = math.max(0, math.min(limit, offset + delta))
    end
    s.scroll_steps = nil
    if offset == follow then
      s.anchor = nil
    else
      s.anchor = position_at(parts, offset)
      if s.anchor.part == "chat" then
        s.mark =
          api.nvim_buf_set_extmark(s.chat, s.namespace, s.anchor.line - 1, 0, { id = s.mark, right_gravity = false })
      end
    end
  end
  place(s, "backdrop", s.blank_buf, 0, s.height)
  local views = {}
  for _, part in ipairs(parts) do
    local row, size, skip = slice(part, offset, s.height)
    local name = part.part == "chat" and "reader" or part.part == "draft" and "preview" or part.part
    if part.part == "draft" and not s.anchor then
      size = 0
    end
    local buf = part.part == "draft" and s.buf
      or part.part == "top" and s.top_buf
      or part.part == "bottom" and s.bottom_buf
      or s.chat
    local win = place(s, name, buf, row, size)
    if size > 0 then
      if part.win then
        display(win, position(part, skip))
      end
      if buf == s.chat then
        views[#views + 1] = win
      end
    end
  end
  vim.b[s.chat].codex_chat_views = views
  vim.b[s.chat].codex_chat_view = views[1]
end

function M.refresh(s)
  if s.queued then
    return
  end
  s.queued = true
  vim.schedule(function()
    s.queued = false
    draw(s)
  end)
end

function M.resume(s)
  s.suspended = false
  s.anchor = nil
  s.geometry = s.geometry or {}
  s.width = api.nvim_win_get_width(s.term.win)
  if not s.blank_buf then
    s.blank_buf = api.nvim_create_buf(false, true)
    s.top_buf = api.nvim_create_buf(false, true)
    s.bottom_buf = api.nvim_create_buf(false, true)
  end
  api.nvim_buf_set_lines(s.top_buf, 0, -1, false, { string.rep(top_edge[1], s.width) })
  api.nvim_buf_set_lines(s.bottom_buf, 0, -1, false, { string.rep(bottom_edge[1], s.width) })
  if not valid(s.win) then
    place(s, "win", s.buf, 0, 1)
    if s.cursor then
      api.nvim_win_set_cursor(s.win, { math.min(s.cursor[1], api.nvim_buf_line_count(s.buf)), s.cursor[2] })
    end
  end
  draw(s)
end

function M.close(s)
  s.suspended = true
  s.anchor, s.scroll_steps = nil, nil
  if api.nvim_buf_is_valid(s.chat) then
    vim.b[s.chat].codex_chat_view = nil
    vim.b[s.chat].codex_chat_views = nil
  end
  for _, name in ipairs({ "reader", "preview", "footer", "top", "bottom", "backdrop", "win" }) do
    if valid(s[name]) then
      api.nvim_win_close(s[name], true)
    end
    s[name] = nil
  end
  s.geometry = {}
end

local function scroll(s, delta)
  if delta == 0 or s.suspended or not s.prompt or s.handoff or s.editor_frame then
    return
  end
  -- Redraw once for a burst. Preserve direction changes at the two limits.
  s.scroll_steps = s.scroll_steps or {}
  local steps = s.scroll_steps
  if #steps > 0 and steps[#steps] * delta > 0 then
    steps[#steps] = steps[#steps] + delta
  else
    steps[#steps + 1] = delta
  end
  M.refresh(s)
end

-- Flash keeps f/F/t/T active across redraws. When /resume or /fork clears
-- scrollback, its saved row can disappear before the next CursorMoved event.
local function dismiss_stale_motion(buf, first)
  local char = package.loaded["flash.plugins.char"]
  local state = char and char.state
  if state and state.visible and valid(state.win) and api.nvim_win_get_buf(state.win) == buf then
    if state.pos and first < state.pos[1] then
      state:hide()
    end
  end
end

function M.attach(s)
  s.suspended = true
  s.namespace = api.nvim_create_namespace("codex-viewport-" .. s.buf)
  local group = api.nvim_create_augroup("CodexViewport" .. s.buf, { clear = true })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if not s.suspended and win == s.win then
        s.cursor = api.nvim_win_get_cursor(win)
        vim.schedule(function()
          if s.win == win and not valid(win) then
            M.close(s)
          end
        end)
      end
    end,
  })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    buffer = s.buf,
    callback = function()
      M.refresh(s)
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      M.refresh(s)
    end,
  })
  for _, buf in ipairs({ s.chat, s.buf }) do
    api.nvim_buf_attach(buf, false, {
      on_lines = function(_, _, _, first, old_last, new_last)
        if not api.nvim_buf_is_valid(s.chat) then
          return true
        end
        if new_last < old_last then
          dismiss_stale_motion(buf, first)
        end
        if buf == s.buf then
          s.anchor, s.scroll_steps = nil, nil
        end
        M.refresh(s)
      end,
    })
  end
  -- Directional window commands locate neighbours in the tiled layout.
  for _, dir in ipairs({ "h", "j", "k", "l" }) do
    local function neighbour()
      local count = vim.v.count1
      local dest = api.nvim_win_call(s.term.win, function()
        return vim.fn.win_getid(vim.fn.winnr(count .. dir))
      end)
      if dest ~= s.term.win and valid(dest) then
        api.nvim_set_current_win(dest)
      end
    end
    for _, key in ipairs({ "<C-w>" .. dir, "<C-w><C-" .. dir .. ">" }) do
      vim.keymap.set("n", key, neighbour, { buffer = s.buf, desc = "Move to adjacent window" })
    end
  end
  for key, sign in pairs({ ["<PageUp>"] = -1, ["<PageDown>"] = 1 }) do
    vim.keymap.set({ "n", "i" }, key, function()
      scroll(s, sign * math.max(1, s.height - 1))
    end, { buffer = s.buf, desc = "Scroll Codex pane" })
  end
  local click, release = vim.keycode("<LeftMouse>"), vim.keycode("<LeftRelease>")
  local up, down = vim.keycode("<ScrollWheelUp>"), vim.keycode("<ScrollWheelDown>")
  vim.on_key(function(key, typed)
    if s.suspended or not s.prompt or s.handoff or s.editor_frame or not valid(s.win) then
      return
    end
    if key == up or key == down then
      local m = vim.fn.getmousepos()
      if
        vim.tbl_contains({ s.win, s.term.win, s.reader, s.preview, s.footer, s.top, s.bottom, s.backdrop }, m.winid)
      then
        local step = tonumber(vim.o.mousescroll:match("ver:(%d+)")) or 3
        scroll(s, key == up and -step or step)
        return ""
      end
    elseif (key == click or key == release) and s.anchor then
      local m = vim.fn.getmousepos()
      if m.winid == s.preview then
        if key == release and m.line > 0 then
          vim.schedule(function()
            if s.suspended or not s.prompt or not valid(s.win) then
              return
            end
            s.anchor, s.scroll_steps = nil, nil
            draw(s)
            api.nvim_set_current_win(s.win)
            api.nvim_win_set_cursor(s.win, { m.line, math.max(0, m.column - 1) })
          end)
        end
        return ""
      end
    elseif
      (s.anchor or s.scroll_steps)
      and typed ~= ""
      and api.nvim_get_current_win() == s.win
      and not vim.fn.keytrans(typed):match("Mouse")
      and not vim.fn.keytrans(typed):match("Release")
      and not vim.fn.keytrans(typed):match("Drag")
      and not vim.fn.keytrans(typed):match("ScrollWheel")
      and not vim.fn.keytrans(typed):match("Page")
    then
      s.anchor, s.scroll_steps = nil, nil
      M.refresh(s)
    end
  end, s.namespace)
  api.nvim_create_autocmd("BufWipeout", {
    buffer = s.chat,
    once = true,
    callback = function()
      vim.on_key(nil, s.namespace)
      api.nvim_del_augroup_by_id(group)
      vim.schedule(function()
        for _, buf in ipairs({ s.blank_buf, s.top_buf, s.bottom_buf }) do
          if api.nvim_buf_is_valid(buf) then
            api.nvim_buf_delete(buf, { force = true })
          end
        end
      end)
    end,
  })
end
return M
