local M = {}
local api, fn = vim.api, vim.fn
local sessions, free_namespaces = {}, {}
local screen_rows = require("config.screen_rows")
local skip_columns = screen_rows.skip_columns

local highlights = {
  old = {
    Folded = "ReviewDiffFold",
    DiffAdd = "ReviewDiffRemoved",
    DiffChange = "ReviewDiffOldLine",
    DiffText = "ReviewDiffRemoved",
    DiffTextAdd = "ReviewDiffRemoved",
    DiffDelete = "ReviewDiffFiller",
  },
  new = {
    Folded = "ReviewDiffFold",
    DiffAdd = "ReviewDiffAdded",
    DiffChange = "ReviewDiffNewLine",
    DiffText = "ReviewDiffAddedText",
    DiffTextAdd = "ReviewDiffAddedText",
    DiffDelete = "ReviewDiffFiller",
  },
}

local foldtext = "v:lua.require'config.diff_view'.fold_label()"

function M.fold_label()
  local count = vim.v.foldend - vim.v.foldstart + 1
  local label = ("▸ %d %s folded"):format(count, count == 1 and "line" or "lines")
  local win = fn.getwininfo(api.nvim_get_current_win())[1]
  local padding = math.max(0, win.width - win.textoff - fn.strdisplaywidth(label))
  return (" "):rep(math.floor(padding / 2)) .. label .. (" "):rep(math.ceil(padding / 2))
end

local function style(pane)
  api.nvim_win_call(pane.win, function()
    if vim.wo.foldtext ~= foldtext then
      pane.previous_foldtext = vim.wo.foldtext
      vim.wo.foldtext = foldtext
    end
    local current = vim.opt_local.winhighlight:get()
    local changed = false
    for group, target in pairs(pane.highlights) do
      if current[group] ~= target then
        changed = true
        pane.previous[group] = current[group]
      end
    end
    if changed then
      vim.opt_local.winhighlight:append(pane.highlights)
    end
    if not vim.wo.wrap then
      vim.wo.wrap = true
    end
    if not vim.wo.linebreak then
      vim.wo.linebreak = true
    end
  end)
end

local function same_buffer(pane)
  return api.nvim_win_is_valid(pane.win) and api.nvim_win_get_buf(pane.win) == pane.buf
end

-- 'scrollopt' is global. While this comparison is active, switching to a
-- pane full of filler must not replay its unapplied scrollbind offset.
local function enter_tab(s)
  if vim.tbl_contains(vim.opt.scrollopt:get(), "jump") then
    vim.opt.scrollopt:remove("jump")
    s.restore_jump = true
  end
end

local function leave_tab(s)
  if s.restore_jump then
    vim.opt.scrollopt:append("jump")
    s.restore_jump = nil
  end
end

local function hide_gap(s)
  if s.gap_win and api.nvim_win_is_valid(s.gap_win) then
    api.nvim_win_close(s.gap_win, true)
  end
  s.gap_win = nil
end

local function restore_bindings(s)
  hide_gap(s)
  local pane = s.unbound
  if pane and api.nvim_win_is_valid(pane.win) then
    vim.wo[pane.win].scrolloff = s.gap_scrolloff
    if vim.wo[pane.win].diff then
      vim.wo[pane.win].cursorbind = s.gap_cursorbind
      vim.wo[pane.win].scrollbind = true
    end
  end
  if pane then
    local content = pane == s.panes[1] and s.panes[2] or s.panes[1]
    if api.nvim_win_is_valid(content.win) then
      vim.wo[content.win].scrolloff = s.content_scrolloff
    end
  end
  s.unbound = nil
end

local function close(s, closing_win)
  if sessions[s.tab] ~= s then
    return
  end
  leave_tab(s)
  restore_bindings(s)
  sessions[s.tab] = nil
  vim.on_key(nil, s.ns)
  api.nvim_del_augroup_by_id(s.group)
  for _, pane in ipairs(s.panes) do
    if api.nvim_buf_is_loaded(pane.buf) then
      api.nvim_buf_clear_namespace(pane.buf, s.ns, 0, -1)
    end
    if pane.win ~= closing_win and same_buffer(pane) then
      api.nvim_win_call(pane.win, function()
        if vim.wo.foldtext == foldtext then vim.wo.foldtext = pane.previous_foldtext or vim.go.foldtext end
        local current = vim.opt_local.winhighlight:get()
        for group, target in pairs(pane.highlights) do
          if current[group] == target then
            current[group] = pane.previous[group]
          end
        end
        vim.opt_local.winhighlight = current
      end)
    end
  end
  table.insert(free_namespaces, s.ns)
end

local function text_height(line)
  -- Starting at column zero excludes both native filler and our previous virtual rows.
  return api.nvim_win_text_height(0, { start_row = line - 1, start_vcol = 0, end_row = line - 1 }).all
end

-- A slot is one paired logical diff row, before either side wraps. A native
-- filler occupies a slot too. Closed folds retain the slot numbers of the
-- source lines they cover, so the next hunk still pairs with the right line.
local function measure(pane)
  return api.nvim_win_call(pane.win, function()
    local info = fn.getwininfo(pane.win)[1]
    pane.width, pane.textoff = info.width, info.textoff
    pane.hatch = vim.opt.fillchars:get().diff or "-"
    pane.text, pane.by_line, pane.fold_ends = {}, {}, {}
    local rows, count = {}, api.nvim_buf_line_count(pane.buf)
    local line, slot = 1, 0
    while line <= count + 1 do
      local filler = fn.diff_filler(line)
      for _ = 1, filler do
        slot = slot + 1
        rows[#rows + 1] = { slot = slot, after = line - 1, height = 1 }
      end
      if line > count then
        break
      end
      local fold_end = fn.foldclosedend(line)
      local last = math.max(line, fold_end)
      slot = slot + 1
      local row = { slot = slot, line = line, after = last, height = text_height(line), filler = filler }
      rows[#rows + 1] = row
      pane.text[#pane.text + 1] = row
      pane.by_line[line] = row
      if fold_end >= line then
        pane.fold_ends[last] = true
        slot = slot + last - line
        -- Native diff folds contain only common lines. A manual fold may span a hunk.
        if vim.wo.foldmethod ~= "diff" then
          for hidden = line + 1, last do
            slot = slot + fn.diff_filler(hidden)
          end
        end
      end
      line = last + 1
    end
    return rows
  end)
end

local function add_padding(pane, padding, after, count)
  -- Marks on a closed fold are hidden. Attach padding above the next line
  -- in that case, and above line one for a leading insertion.
  local above = after == 0 or (pane.fold_ends[after] and after < api.nvim_buf_line_count(pane.buf))
  local anchor = above and -(after + 1) or after
  padding[anchor] = (padding[anchor] or 0) + count
end

local function paint(pane, ns, padding)
  local tick = api.nvim_buf_get_changedtick(pane.buf)
  if
    pane.tick == tick
    and pane.painted_width == pane.width
    and pane.painted_hatch == pane.hatch
    and vim.deep_equal(pane.padding, padding)
  then
    return
  end
  api.nvim_buf_clear_namespace(pane.buf, ns, 0, -1)
  local stripe = { { pane.hatch:rep(pane.width), "ReviewDiffFiller" } }
  for anchor, count in pairs(padding) do
    local lines = {}
    for i = 1, count do
      lines[i] = stripe
    end
    api.nvim_buf_set_extmark(pane.buf, ns, math.abs(anchor) - 1, 0, {
      virt_lines = lines,
      virt_lines_above = anchor < 0,
    })
  end
  pane.padding, pane.tick, pane.painted_width, pane.painted_hatch = padding, tick, pane.width, pane.hatch
end

local function align(s)
  local old, new = unpack(s.panes)
  local old_rows, new_rows = measure(old), measure(new)
  local old_pad, new_pad = {}, {}
  local i, j, old_end, new_end, screen = 1, 1, 0, 0, 0
  while old_rows[i] or new_rows[j] do
    local left, right = old_rows[i], new_rows[j]
    local slot = math.min(left and left.slot or math.huge, right and right.slot or math.huge)
    local old_height, new_height = 0, 0
    if left and left.slot == slot then
      left.top, old_height, old_end = screen, left.height, left.after
      i = i + 1
    end
    if right and right.slot == slot then
      right.top, new_height, new_end = screen, right.height, right.after
      j = j + 1
    end
    if old_height < new_height then
      add_padding(old, old_pad, old_end, new_height - old_height)
    elseif new_height < old_height then
      add_padding(new, new_pad, new_end, old_height - new_height)
    end
    screen = screen + math.max(old_height, new_height)
  end
  s.has_padding = next(old_pad) ~= nil or next(new_pad) ~= nil
  s.height = screen
  for _, pane in ipairs(s.panes) do
    local finish, max_gap = 0, 0
    for _, row in ipairs(pane.text) do
      max_gap = math.max(max_gap, row.top - finish)
      finish = row.top + row.height
    end
    pane.max_gap = math.max(max_gap, screen - finish)
  end
  paint(old, s.ns, old_pad)
  paint(new, s.ns, new_pad)
  api.nvim_exec_autocmds("User", {
    pattern = "ReviewDiffLayoutChanged",
    modeline = false,
    data = { old.win, new.win },
  })
end

local function visible_layout_changed(pane)
  return api.nvim_win_call(pane.win, function()
    local info = fn.getwininfo(pane.win)[1]
    if
      pane.width ~= info.width
      or pane.textoff ~= info.textoff
      or pane.tick ~= api.nvim_buf_get_changedtick(pane.buf)
    then
      return true
    end
    local line = info.topline
    while line <= info.botline do
      local row = pane.by_line[line]
      if
        not row
        or row.after ~= math.max(line, fn.foldclosedend(line))
        or row.filler ~= fn.diff_filler(line)
        or row.height ~= text_height(line)
      then
        return true
      end
      line = row.after + 1
    end
    return false
  end)
end

local function view_top(pane, view)
  local row = pane.by_line[view.topline]
  if not row then
    return
  end
  return screen_rows.view_top(pane.win, row.top, view)
end

local function row_at(pane, top)
  local lo, hi = 1, #pane.text + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    local row = pane.text[mid]
    if row.top + row.height <= top then
      lo = mid + 1
    else
      hi = mid
    end
  end
  return pane.text[lo], pane.text[lo - 1]
end

local function set_view_top(pane, top, view)
  local row = row_at(pane, top)
  if not row or row.top - top >= screen_rows.height(pane.win) then
    return
  end
  api.nvim_win_call(pane.win, function()
    view = view or {}
    view.topline, view.topfill = row.line, math.max(0, row.top - top)
    view.skipcol = skip_columns(row.line, top - row.top)
    fn.winrestview(view)
  end)
end

-- Native scrollbind tracks logical lines. Translate the part of a wrapped
-- line at the top into a continuation or filler on the other side.
local function sync_scroll(from, to)
  if not (vim.wo[from.win].scrollbind and vim.wo[to.win].scrollbind) then
    return
  end
  local view = api.nvim_win_call(from.win, fn.winsaveview)
  -- The displayed filler is capped at one viewport and loses the exact offset.
  if view.topfill > 0 and view.topfill >= screen_rows.height(from.win) - 1 then
    return
  end
  local top = view_top(from, view)
  local peer_top = view_top(to, api.nvim_win_call(to.win, fn.winsaveview))
  local last = from.text[#from.text]
  if last and view.topline == last.line and peer_top and peer_top >= last.top + last.height then
    return
  end
  -- Only correct wrapping within a shared viewport. Focusing a pane can
  -- move its cursor out of filler without scrolling the other pane.
  local height = math.min(screen_rows.height(from.win), screen_rows.height(to.win))
  if not top or top == peer_top or (peer_top and math.abs(top - peer_top) >= height) then
    return
  end
  set_view_top(to, top)
end

-- Neovim always leaves at least one real buffer line visible. When the
-- entire viewport belongs to the other revision, cover that out-of-place
-- line with filler and show which lines the wheel is passing.
local function show_gap(s, blank, content, top)
  local height = screen_rows.height(blank.win)
  local width = api.nvim_win_get_width(blank.win)
  local prefix = content == s.panes[2] and "+" or "-"
  local gutter = math.max(blank.textoff, #tostring(api.nvim_buf_line_count(content.buf)) + 2)
  local stripe = blank.hatch:rep(math.max(0, width - gutter))
  local lines, previous = {}, nil
  for i = 1, height do
    local row = row_at(content, top + i - 1)
    local label = row and row ~= previous and prefix .. row.line or ""
    lines[i] = (" "):rep(math.max(0, gutter - #label - 1)) .. label .. " " .. stripe
    previous = row
  end
  if
    s.gap_win
    and api.nvim_win_is_valid(s.gap_win)
    and (api.nvim_win_get_width(s.gap_win) ~= width or api.nvim_win_get_height(s.gap_win) ~= height)
  then
    hide_gap(s)
  end
  if not s.gap_win or not api.nvim_win_is_valid(s.gap_win) then
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    s.gap_win = api.nvim_open_win(buf, false, {
      relative = "win",
      win = blank.win,
      row = 0,
      col = 0,
      width = width,
      height = height,
      style = "minimal",
      focusable = false,
      mouse = false,
      noautocmd = true,
      zindex = 1,
      border = "none",
    })
    vim.wo[s.gap_win].wrap = false
    vim.wo[s.gap_win].winhighlight = "Normal:ReviewDiffFiller,NormalNC:ReviewDiffFiller"
    fn.matchadd("LineNr", [[^\s*[+-]\d\+]], 10, -1, { window = s.gap_win })
  end
  api.nvim_buf_set_lines(api.nvim_win_get_buf(s.gap_win), 0, -1, false, lines)
end

local function position_gap(s, blank, content, top)
  local height = screen_rows.height(blank.win)
  local row, prev = row_at(blank, top)
  local anchor = row or prev
  local fill = row and math.max(0, row.top - top) or height
  if row and fill > 0 then
    -- Use the rendered row at the far edge. A partly visible wrapped line
    -- can consume a different number of rows at the two window widths.
    local peer = row_at(content, row.top)
    if peer and peer.top == row.top then
      local screen = fn.screenpos(content.win, peer.line, 1).row
      local info = fn.getwininfo(content.win)[1]
      fill = screen > 0 and math.max(0, screen - info.winrow - info.winbar) or math.max(fill, height)
    end
  end
  api.nvim_win_call(blank.win, function()
    local skip = row and skip_columns(row.line, top - row.top) or 0
    local cursor = skip > 0 and row_at(blank, anchor.top + anchor.height) or anchor
    cursor = cursor and cursor.top < top + height and cursor or anchor
    s.gap_cursor = cursor.line
    fn.winrestview({
      topline = anchor.line,
      topfill = row and math.min(height - 1, fill) or 0,
      skipcol = skip,
      lnum = cursor.line,
      col = cursor == anchor and math.max(0, fn.virtcol2col(0, anchor.line, skip + 1) - 1) or 0,
    })
  end)
  if fill >= height and top >= s.gap_start and top < s.gap_end then
    show_gap(s, blank, content, top)
  else
    hide_gap(s)
  end
  s.gap_top = top
end

local function bind_gap(s, blank, content)
  s.gap_cursorbind = vim.wo[blank.win].cursorbind
  s.gap_scrolloff = api.nvim_get_option_value("scrolloff", { win = blank.win, scope = "local" })
  s.content_scrolloff = api.nvim_get_option_value("scrolloff", { win = content.win, scope = "local" })
  vim.wo[content.win].scrolloff = 0
  vim.wo[blank.win].cursorbind = false
  vim.wo[blank.win].scrollbind = false
  vim.wo[blank.win].scrolloff = 0
  s.unbound = blank
end

-- A wheel event over a long stretch of filler has no unique buffer line.
-- Scroll the side with text by screen rows and show whatever part of the
-- gap the other window can represent, keeping keyboard focus in place.
local function scroll_gap(s, blank, content, step)
  local height = screen_rows.height(blank.win)
  if blank.max_gap < height or (s.unbound and s.unbound ~= blank) then
    return
  end
  local view = api.nvim_win_call(content.win, fn.winsaveview)
  local top = view_top(content, view)
  if not top or view.topfill > 0 then
    return
  end
  local probe = math.max(0, top + step)
  -- Keep the content pane in charge through the surrounding viewport.
  -- Rebinding at its first row lets scrolloff pull the cursor across the gap.
  local row, prev = row_at(blank, probe)
  local first = prev and prev.top + prev.height or 0
  local last = row and row.top or s.height
  local inside = probe >= first and probe < last
  if s.unbound ~= blank then
    if not inside or last - first < height then
      return
    end
    bind_gap(s, blank, content)
  end
  if inside then
    s.gap_anchor = row and row.line
    s.gap_start, s.gap_end = first, last
  end
  local after = api.nvim_win_call(content.win, function()
    -- On entry the inactive cursor may already be outside its viewport.
    if view.lnum < view.topline or view.lnum > fn.line("w$") then
      view.lnum = view.topline
      view.col = math.max(0, fn.virtcol2col(0, view.topline, view.skipcol + 1) - 1)
      fn.winrestview(view)
    end
    local key = vim.keycode(step > 0 and "<C-e>" or "<C-y>")
    vim.cmd.normal({ bang = true, args = { math.abs(step) .. key } })
    return view_top(content, fn.winsaveview())
  end)
  if after then
    position_gap(s, blank, content, after)
  end
  return true
end

local function observe(pane)
  local view = api.nvim_win_call(pane.win, fn.winsaveview)
  local row = pane.by_line[view.topline]
  if view.skipcol > 0 and row and row.after > row.line then
    -- Scrollbind can carry a wrapped line's offset into a one-row fold.
    api.nvim_win_call(pane.win, function()
      fn.winrestview({ skipcol = 0 })
    end)
    view.skipcol = 0
  end
  local previous = pane.view
  pane.view = view
  return not previous
    or view.topline ~= previous.topline
    or view.topfill ~= previous.topfill
    or view.skipcol ~= previous.skipcol
end

local function refresh(s, full, source)
  if sessions[s.tab] ~= s or api.nvim_get_current_tabpage() ~= s.tab then
    return
  end
  for _, pane in ipairs(s.panes) do
    if not same_buffer(pane) or not vim.wo[pane.win].diff then
      return close(s)
    end
  end
  local rebuild = full or visible_layout_changed(s.panes[1]) or visible_layout_changed(s.panes[2])
  if rebuild then
    align(s)
  end
  if s.unbound then
    if api.nvim_get_current_win() == s.unbound.win and api.nvim_win_get_cursor(s.unbound.win)[1] ~= s.gap_cursor then
      -- A normal cursor motion in the gap pane selects a real line again.
      local blank = s.unbound
      restore_bindings(s)
      api.nvim_win_call(blank.win, function()
        vim.cmd.syncbind()
      end)
      return
    end
    local other = s.unbound == s.panes[1] and s.panes[2] or s.panes[1]
    local top = view_top(other, api.nvim_win_call(other.win, fn.winsaveview))
    local height = screen_rows.height(s.unbound.win)
    if rebuild then
      local anchor = s.unbound.by_line[s.gap_anchor]
      s.gap_end = anchor and anchor.top or (s.gap_anchor and 0 or s.height)
      local _, previous = row_at(s.unbound, s.gap_end - 1)
      s.gap_start = previous and previous.top + previous.height or 0
    end
    if not top or s.gap_end <= s.gap_start or top + height <= s.gap_start or top >= s.gap_end + height then
      if top and top ~= s.gap_top then
        position_gap(s, s.unbound, other, top)
      end
      restore_bindings(s)
    elseif rebuild or s.gap_top ~= top or (source and not s.gap_win) then
      position_gap(s, s.unbound, other, top)
    end
  end
  if not s.has_padding then
    return
  end
  local old, new = unpack(s.panes)
  local focused = api.nvim_get_current_win()
  local driver, follower
  if focused == old.win then
    driver, follower = old, new
  elseif focused == new.win then
    driver, follower = new, old
  else
    return
  end
  -- Native scrolling of an unfocused window does not move the focused
  -- cursor. Replaying that scroll backwards would undo the wheel event.
  local moved = observe(driver)
  if (moved or rebuild) and (not source or source == focused) then
    sync_scroll(driver, follower)
  end
  observe(follower)
end

local function queue(s, full, source)
  if api.nvim_get_current_tabpage() ~= s.tab then
    return
  end
  s.full, s.source = s.full or full, source or s.source
  if s.pending then
    return
  end
  s.pending = true
  vim.schedule(function()
    local rebuild, win = s.full, s.source
    s.pending, s.full, s.source = false, false, nil
    refresh(s, rebuild, win)
  end)
end

local function open_clicked_fold(s)
  local mouse = fn.getmousepos()
  local left, right = unpack(s.panes)
  if mouse.line == 0 or (mouse.winid ~= left.win and mouse.winid ~= right.win) then
    return
  end
  local clicked = mouse.winid == left.win and left or right
  if clicked == s.unbound and s.gap_win then
    return
  end
  local first = api.nvim_win_call(clicked.win, function()
    return fn.foldclosed(mouse.line)
  end)
  if first < 1 or fn.screenpos(clicked.win, first, 1).row ~= mouse.screenrow then
    return
  end
  refresh(s)
  local fold = sessions[s.tab] == s and clicked.by_line[first]
  if not fold then
    return
  end
  local anchors = {}
  for i, pane in ipairs(s.panes) do
    anchors[i] = api.nvim_win_call(pane.win, function()
      return { view = fn.winsaveview(), row = fn.winline(), vcol = fn.virtcol(".") }
    end)
  end
  -- Address the folds by their shared diff row. Their buffer line numbers can differ.
  for _, pane in ipairs(s.panes) do
    local row = row_at(pane, fold.top)
    if row and row.slot == fold.slot then
      api.nvim_win_call(pane.win, function()
        if fn.foldclosed(row.line) ~= -1 then
          vim.cmd.foldopen({ range = { row.line } })
        end
      end)
    end
  end
  align(s)
  for i, pane in ipairs(s.panes) do
    local anchor = anchors[i]
    local height = api.nvim_win_text_height(pane.win, { end_row = anchor.view.lnum - 1, end_vcol = anchor.vcol }).all
    -- Bind from the new top. Replaying the old scroll delta would move the other cursor.
    local bound = vim.wo[pane.win].scrollbind
    vim.wo[pane.win].scrollbind = false
    set_view_top(pane, math.max(0, height - anchor.row), anchor.view)
    vim.wo[pane.win].scrollbind = bound
    -- Discard the pre-fold origin of this window's Snacks scroll animation.
    local scroll = package.loaded["snacks.scroll"]
    if scroll and scroll.enabled then
      local enabled = vim.b[pane.buf].snacks_scroll
      vim.b[pane.buf].snacks_scroll = false
      pcall(scroll.check, pane.win)
      vim.b[pane.buf].snacks_scroll = enabled
    end
  end
  return true
end

function M.pair(win)
  local s = sessions[api.nvim_win_get_tabpage(win)]
  if s and (win == s.panes[1].win or win == s.panes[2].win) and same_buffer(s.panes[1]) and same_buffer(s.panes[2]) then
    return s.panes[1].win, s.panes[2].win
  end
end

local function has_diff_peer()
  -- Neovim can keep 'diff' set in an ordinary tab after the comparison closes.
  local buf = api.nvim_get_current_buf()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.wo[win].diff and api.nvim_win_get_buf(win) ~= buf then
      return true
    end
  end
  return false
end

function M.map_hunks(buf, goto_hunk)
  local function map(key, motion, direction, desc)
    vim.keymap.set("n", key, function()
      if vim.wo.diff and has_diff_peer() then
        vim.cmd.normal({ vim.v.count1 .. motion, bang = true })
      elseif goto_hunk then
        goto_hunk(direction)
      else
        vim.cmd.normal({ vim.v.count1 .. key, bang = true })
      end
    end, { buffer = buf, desc = desc })
  end
  map("]h", "]c", "next", "Next Hunk")
  map("[h", "[c", "prev", "Prev Hunk")
end

function M.new_tab()
  -- Split the existing buffer so there is no listed placeholder when set_buffers replaces it.
  vim.cmd("tab split")
  if vim.wo.diff then
    vim.cmd.diffoff()
  end
  local left = api.nvim_get_current_win()
  vim.cmd("rightbelow vsplit")
  return left, api.nvim_get_current_win()
end

-- Line positions and total height from the same layout that synchronizes the panes.
function M.screen_rows(win)
  local s = sessions[api.nvim_win_get_tabpage(win)]
  if s then
    for i, pane in ipairs(s.panes) do
      if pane.win == win and s.height and same_buffer(pane) and pane.tick == api.nvim_buf_get_changedtick(pane.buf) then
        local top = pane == s.unbound and s.gap_top or view_top(pane, api.nvim_win_call(win, fn.winsaveview))
        -- A leading insertion can fill the window before the first wheel
        -- or drag event creates the gap overlay.
        local height = screen_rows.height(win)
        if not s.unbound and pane.max_gap >= height and vim.wo[win].scrollbind then
          local other = s.panes[3 - i]
          if same_buffer(other) and vim.wo[other.win].scrollbind then
            local peer = view_top(other, api.nvim_win_call(other.win, fn.winsaveview))
            if peer then
              local row = row_at(pane, peer)
              if not row or row.top - peer >= height then
                top = peer
              end
            end
          end
        end
        return pane.by_line, s.height, top
      end
    end
  end
end

-- A scrollbar drag runs with focus in the float, so native scrollbind
-- only catches up on release. Place both panes at the same display row now.
function M.scroll_to(win, top)
  local left, right = M.pair(win)
  if not left then
    return
  end
  local s = sessions[api.nvim_win_get_tabpage(win)]
  if not s.height then
    return
  end
  for _, pane in ipairs(s.panes) do
    if
      pane.tick ~= api.nvim_buf_get_changedtick(pane.buf)
      or not vim.wo[pane.win].diff
      or (not vim.wo[pane.win].scrollbind and pane ~= s.unbound)
    then
      return
    end
  end

  local blank, content, first, last, anchor
  for index, pane in ipairs(s.panes) do
    local row, prev = row_at(pane, top)
    local start = prev and prev.top + prev.height or 0
    local finish = row and row.top or s.height
    if top >= start and top < finish and finish - start >= screen_rows.height(pane.win) then
      blank, content = pane, s.panes[3 - index]
      first, last, anchor = start, finish, row and row.line
      break
    end
  end
  if s.unbound and s.unbound ~= blank then
    restore_bindings(s)
  end
  if blank then
    if not s.unbound then
      bind_gap(s, blank, content)
    end
    s.gap_start, s.gap_end, s.gap_anchor = first, last, anchor
  end
  for _, pane in ipairs(s.panes) do
    if pane ~= blank then
      local height = screen_rows.height(pane.win)
      local middle = top + math.floor(height / 2)
      local cursor, prev = row_at(pane, middle)
      if not cursor or cursor.top >= top + height then
        cursor = prev
      end
      if cursor then
        local view = api.nvim_win_call(pane.win, function()
          return screen_rows.cursor(cursor.line, math.min(middle - cursor.top, cursor.height - 1))
        end)
        set_view_top(pane, top, view)
      end
    end
  end
  if blank then
    position_gap(s, blank, content, top)
  end
  return win == left and right or left
end

function M.detach(win)
  local s = sessions[api.nvim_win_get_tabpage(win)]
  if not s then
    return
  end
  close(s)
  -- History keeps the old buffers loaded. Remove them from Neovim's
  -- comparison while they are still displayed in their diff windows.
  for _, pane in ipairs(s.panes) do
    if vim.wo[pane.win].diff then
      api.nvim_win_call(pane.win, function()
        vim.cmd.diffoff()
      end)
    end
  end
end

-- Replace the native diff as a pair. Hidden buffers from history would
-- otherwise keep participating in the comparison.
function M.set_buffers(left, right, buffers)
  local wins = { left, right }
  local s = sessions[api.nvim_win_get_tabpage(left)]
  local old, new = M.pair(left)
  if old == left and new == right and s.panes[1].buf == buffers[1] and s.panes[2].buf == buffers[2] then
    restore_bindings(s)
  else
    M.detach(left)
    for i, win in ipairs(wins) do
      if api.nvim_win_get_buf(win) ~= buffers[i] then
        api.nvim_win_set_buf(win, buffers[i])
      end
    end
  end
  for _, win in ipairs(wins) do
    api.nvim_win_call(win, function()
      vim.cmd.diffthis()
    end)
  end
  M.attach(left, right)
end

function M.attach(old_win, new_win)
  local tab = api.nvim_win_get_tabpage(old_win)
  local s = sessions[tab]
  if s then
    if
      s.panes[1].win == old_win
      and s.panes[2].win == new_win
      and same_buffer(s.panes[1])
      and same_buffer(s.panes[2])
    then
      for _, pane in ipairs(s.panes) do
        style(pane)
      end
      return queue(s, false)
    end
    close(s)
  end
  local function pane(win, groups)
    return { win = win, buf = api.nvim_win_get_buf(win), highlights = groups, previous = {} }
  end
  s = {
    tab = tab,
    panes = { pane(old_win, highlights.old), pane(new_win, highlights.new) },
    ns = table.remove(free_namespaces) or api.nvim_create_namespace(""),
    group = api.nvim_create_augroup("ReviewDiffView" .. tab, { clear = true }),
  }
  sessions[tab] = s
  for _, p in ipairs(s.panes) do
    style(p)
  end
  api.nvim__ns_set(s.ns, { wins = { old_win, new_win } })

  local wheel_up, wheel_down = vim.keycode("<ScrollWheelUp>"), vim.keycode("<ScrollWheelDown>")
  local up, down = vim.keycode("<C-y>"), vim.keycode("<C-e>")
  local click, drag, release = vim.keycode("<LeftMouse>"), vim.keycode("<LeftDrag>"), vim.keycode("<LeftRelease>")
  local fold_press
  vim.on_key(function(key)
    if key == click then
      fold_press = api.nvim_get_current_tabpage() == tab and fn.mode() == "n" and open_clicked_fold(s)
      return fold_press and "" or nil
    elseif fold_press and (key == drag or key == release) then
      fold_press = key == drag
      return ""
    end
    local wheel = key == wheel_up or key == wheel_down
    if not wheel and key ~= up and key ~= down then
      return
    end
    if not s.height or api.nvim_get_current_tabpage() ~= tab or fn.mode() ~= "n" then
      return
    end
    local target = wheel and fn.getmousepos().winid or api.nvim_get_current_win()
    if target ~= old_win and target ~= new_win then
      return
    end
    local step = wheel and (tonumber(vim.o.mousescroll:match("ver:(%d+)")) or 3) or vim.v.count1
    if step == 0 then
      return
    end
    if key == wheel_up or key == up then
      step = -step
    end
    for _, pane in ipairs(s.panes) do
      if
        not same_buffer(pane)
        or not vim.wo[pane.win].diff
        or (not vim.wo[pane.win].scrollbind and pane ~= s.unbound)
      then
        return
      end
    end
    local left, right = unpack(s.panes)
    if scroll_gap(s, left, right, step) or scroll_gap(s, right, left, step) then
      return ""
    end
    local focused = api.nvim_get_current_win()
    if wheel and target ~= focused and (focused == old_win or focused == new_win) then
      -- Neovim scrolls an unfocused window under the mouse independently.
      -- Run the same screen-row motion in the focused, scroll-bound pane.
      local count = math.abs(step) == 1 and "" or tostring(math.abs(step))
      api.nvim_feedkeys(count .. (step > 0 and down or up), "in", false)
      return ""
    end
  end, s.ns)

  if tab == api.nvim_get_current_tabpage() then
    enter_tab(s)
  end
  api.nvim_create_autocmd({ "TabEnter", "TabLeave" }, {
    group = s.group,
    callback = function(ev)
      if api.nvim_get_current_tabpage() == tab then
        if ev.event == "TabEnter" then
          enter_tab(s)
        else
          restore_bindings(s)
          leave_tab(s)
        end
      end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = s.group,
    pattern = { tostring(old_win), tostring(new_win) },
    once = true,
    callback = function(ev)
      close(s, tonumber(ev.match))
    end,
  })
  api.nvim_create_autocmd({ "DiffUpdated", "TextChanged", "TextChangedI", "WinResized", "TabEnter" }, {
    group = s.group,
    callback = function(ev)
      if ev.event:match("^TextChanged") and ev.buf ~= s.panes[1].buf and ev.buf ~= s.panes[2].buf then
        return
      end
      queue(s, true)
    end,
  })
  api.nvim_create_autocmd("OptionSet", {
    group = s.group,
    pattern = {
      "diff",
      "diffopt",
      "wrap",
      "linebreak",
      "breakindent",
      "showbreak",
      "foldenable",
      "foldlevel",
      "fillchars",
    },
    callback = function()
      queue(s, true)
    end,
  })
  api.nvim_create_autocmd("WinScrolled", {
    group = s.group,
    callback = function()
      local focused = api.nvim_get_current_win()
      for _, p in ipairs(s.panes) do
        if vim.v.event[tostring(p.win)] and (p.win == focused or not vim.v.event[tostring(focused)]) then
          return queue(s, false, p.win)
        end
      end
    end,
  })
  -- Opening a single fold (za/zo) has no OptionSet event.
  api.nvim_create_autocmd("SafeState", {
    group = s.group,
    callback = function()
      if not s.pending then
        refresh(s)
      end
    end,
  })
  queue(s, true)
end

return M
