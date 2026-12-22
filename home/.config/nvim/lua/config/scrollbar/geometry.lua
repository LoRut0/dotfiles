-- Screen rows and track rows are zero-based. The thumb moves over the
-- remaining track, while overview marks use the entire track.
local Index = require("config.scrollbar.index")
local M = {}
local api, fn = vim.api, vim.fn

local function clamp(value, maximum)
  return math.max(0, math.min(value, maximum))
end

-- Keep the existing terminal thumb size for a full viewport. Like VS Code's
-- ScrollbarState, scale its travel independently of how the marks are drawn.
function M.handle(total, visible, height, top)
  if total <= visible or height <= 1 then
    return { first_row = 0, last_row = height - 1 }
  end
  local size = math.min(height - 1, 1 + math.ceil((visible - 1) * (height - 1) / (total - 1)))
  local travel = height - size
  local first = math.floor(clamp(top, total - visible) * travel / (total - visible) + 0.5)
  return { first_row = first, last_row = first + size - 1 }
end

function M.scroll_top(row, height, size, total)
  local travel = height - size
  if travel <= 0 or total <= height then
    return 0
  end
  return math.floor(clamp(row, travel) * (total - height) / travel + 0.5)
end

-- A pair of horizontal Braille dots is one quarter of a terminal row.
local bands = { 0x09, 0x12, 0x24, 0xc0 }
local function glyph(mask)
  return fn.nr2char(0x2800 + mask)
end

-- Project a half-open interval before rounding. Text can wrap across several
-- cells. A short change always gets at least one pair of dots, including EOF.
local function add(cells, mark, top, size, scale, span, limit)
  local first = clamp(math.floor(top * scale / span), limit)
  local last = size and clamp(math.ceil((top + size) * scale / span) - 1, limit) or first
  for quarter = first, math.max(first, last) do
    local row = math.floor(quarter / 4)
    local cell = cells[row]
    if not cell then
      cell = { line = mark.line, type = mark.type, provider = mark.provider, mask = 0, lines = {} }
      cells[row] = cell
    end
    if cell.lines[#cell.lines] ~= mark.line then
      cell.lines[#cell.lines + 1] = mark.line
    end
    cell.mask = bit.bor(cell.mask, bands[quarter % 4 + 1])
  end
end

local function project(state, sources, index)
  local height, total = state.height, state.total
  local span = math.max(1, total - 1)
  local scale = 4 * math.min(height - 1, span)
  if height == 1 then
    span, scale = math.max(1, total), 4
  end
  local groups = {}
  local rows = state.review_rows
  local count = api.nvim_buf_line_count(state.buf)
  local deadline = vim.uv.hrtime() + Index.budget_ns
  for _, mark in ipairs(sources) do
    local kind = mark.type
    if kind ~= "Cursor" and mark.line < count then
      local cells = groups[kind] or {}
      groups[kind] = cells
      local row = rows and rows[mark.line + 1]
      local range = mark.provider == "review_diff"
      local top, size
      if row then
        top, size = row.top, range and row.height
      elseif state.index and state.index.incremental and (state.index.next_block or vim.uv.hrtime() >= deadline) then
        top = state.index:queue_mark(mark.line)
      else
        top, size = index(state):mark(mark.line, range)
      end
      add(cells, mark, top, size, scale, span, height * 4 - 1)
    end
  end
  local marks, mapped = {}, {}
  for _, cells in pairs(groups) do
    for i = 0, height - 1 do
      local cell = cells[i]
      if cell then
        local solid = cell.provider == "review_diff" and cell.mask == 255
          or cell.provider ~= "review_diff" and (total <= height or height == 1)
        cell.text = solid and "┃" or glyph(cell.mask)
        marks[#marks + 1], mapped[#mapped + 1] = cell, i
      end
    end
  end
  return { marks = marks, rows = mapped, groups = groups }
end

-- The pinned plugin accepts point marks. Adapt its two layout steps together
-- so its renderer still owns the floats, highlighting and mouse hit testing.
function M.attach(ctx, group, bound_peer)
  local layout = require("scrollbar.layout")
  local store = require("scrollbar.shared.store")
  local screen, mark_layer = layout.screen, layout.mark_layer
  local clear = layout.clear_screen_cache
  local windows, attached = {}, {}
  local alive = true

  -- The renderer copies only the extent and viewport into its public state.
  -- Remember which coordinate system the last frame used until the next draw.
  function M.measuring(win)
    return windows[win] and windows[win].provisional or false
  end

  local function invalidate(win)
    windows[win] = nil
    clear(win)
  end

  -- The renderer clears its geometry after reserving the right margin.
  -- Only the blocks containing old or new inline pads need measuring again.
  local function clear_screen(win)
    local state = windows[win]
    if state and state.index and state.index:padding_moved() then
      return clear(win)
    end
    invalidate(win)
  end

  -- Record edits under textlock, and measure once, on the next render.
  local function watch(buf)
    if attached[buf] then
      return
    end
    attached[buf] = api.nvim_buf_attach(buf, false, {
      on_lines = function(_, _, _, first, last, updated)
        if not alive then
          return true
        end
        for _, state in pairs(windows) do
          if state.buf == buf and state.index then
            state.index:edit(first, last, updated)
          end
        end
      end,
      on_detach = function()
        attached[buf] = nil
      end,
    })
  end

  local function continue_measurement(state)
    local win, buf, idx = state.win, state.buf, state.index
    if not idx.next_block or state.scheduled then
      return
    end
    state.scheduled = true
    local function step()
      if not alive or windows[win] ~= state or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
        state.scheduled = false
        return
      end
      if not idx.next_block then
        state.scheduled = false
        return
      end
      -- Reconcile edits and moving padding in refresh() before continuing.
      if idx.tick == api.nvim_buf_get_changedtick(buf) and not idx:padding_moved() then
        if not idx:advance() then
          vim.defer_fn(step, 1)
          return
        end
        state.layer = nil
      end
      state.scheduled = false
      require("scrollbar.scheduler").invalidate_window(win)
    end
    vim.defer_fn(step, 1)
  end

  local function index(state)
    if not state.index then
      watch(state.buf)
      state.index = Index.new(state.win, not vim.wo[state.win].diff)
      state.index:refresh(api.nvim_buf_get_changedtick(state.buf), api.nvim_buf_line_count(state.buf))
    end
    return state.index
  end

  local function window(win, height)
    local buf = api.nvim_win_get_buf(win)
    local info = fn.getwininfo(win)[1]
    local width = info.width - info.textoff
    local state = windows[win]
    height = height or info.height
    if not state or state.buf ~= buf or state.height ~= height or state.width ~= width then
      state = { win = win, buf = buf, height = height, width = width }
      windows[win] = state
    end
    return state
  end

  -- A native diff must show at least one real text line. If the entire
  -- viewport is filler, only the peer can report the true position.
  local function native_top(win, state, total)
    local idx = index(state)
    local top, view = idx:view()
    if not vim.wo[win].diff or not vim.wo[win].scrollbind or (view.topfill == 0 and view.lnum < idx.count) then
      return top
    end
    local peer = bound_peer(win)
    if peer then
      local target = window(peer)
      local other = index(target)
      if other.total == total and other.tick == api.nvim_buf_get_changedtick(target.buf) then
        local position = other:view()
        if idx:in_gap(view, position, state.height) then
          return position
        end
      end
    end
    return top
  end

  local function measure(input)
    if not input.marks or input.compact_search then
      return screen(input)
    end
    local win, height = input.source_win, input.height
    local visible = input.viewport_height or height
    local state = window(win, height)
    local buf = state.buf
    local pos = api.nvim_win_get_cursor(win)
    local line = math.max(0, pos[1] - 1)
    local tick = api.nvim_buf_get_changedtick(buf)
    if state.index and state.index:refresh(tick, api.nvim_buf_line_count(buf)) then
      state.layer = nil
    end

    -- Managed reviews already have a complete display-row index. Use
    -- their common coordinate system even over an entire screen of filler.
    local rows, total, top
    if vim.wo[win].diff then
      rows, total, top = require("config.diff_view").screen_rows(win)
    end
    -- A scroll-bound peer and a window under a pressed mouse button can
    -- move without receiving CursorMoved.
    local cursor = rows and rows[line + 1] and rows[line + 1].top
    local provisional = false
    if not cursor then
      local idx = index(state)
      if not idx.total then
        -- Show the line-based ruler immediately. Switch to display rows
        -- once, when the complete index is available.
        provisional = true
        cursor, total, top = line, idx.count, fn.line("w0", win) - 1
      else
        cursor = idx:offset(line)
      end
    end
    if not provisional and pos[2] > 0 and vim.wo[win].wrap then
      local vcol = fn.virtcol(".", 0, win)
      local partial = api.nvim_win_text_height(win, {
        start_row = line,
        start_vcol = 0,
        end_row = line,
        end_vcol = vcol,
      }).all
      cursor = cursor + math.max(0, partial - 1)
    end
    total = total or index(state).total
    top = top or native_top(win, state, total)

    -- Reproject decorations only on a data or layout change, independently
    -- of the moving cursor and thumb (VS Code DecorationsOverviewRuler).
    local review = store._get_window_snapshot(win).marks.review_diff
    local revision = store._get_snapshot(buf).revision
    state.tick = tick
    if
      not state.layer
      or state.total ~= total
      or state.review_rows ~= rows
      or state.revision ~= revision
      or state.review ~= review
    then
      state.total, state.review_rows = total, rows
      state.revision, state.review = revision, review
      state.layer = project(state, input.marks, index)
      state.drawn_line = nil
    end

    if state.drawn_line ~= line or state.cursor ~= cursor then
      local text = "━"
      if total > height and height > 1 then
        local quarter = math.floor(cursor * (height - 1) * 4 / (total - 1))
        text = glyph(bands[quarter % 4 + 1])
      end
      local mark = { provider = "cursor", type = "Cursor", line = line, text = text }
      state.marks = vim.list_extend({ mark }, state.layer.marks)
      state.mapped = vim.list_extend({ layout.map_position(cursor, total, height) }, state.layer.rows)
      state.drawn_line, state.cursor = line, cursor
    end
    state.provisional = state.index and state.index.next_block ~= nil
    if state.provisional then
      continue_measurement(state)
    end
    top = clamp(top, math.max(0, total - 1))
    return {
      total_extent = total,
      viewport_start = top,
      viewport_end = math.min(total - 1, top + visible - 1),
      handle = M.handle(total, visible, height, top),
      mark_rows = state.mapped,
      projected = state.marks,
      groups = state.layer.groups,
    }
  end

  local function draw(input)
    local geo = input.geometry
    if not geo.projected then
      return mark_layer(input)
    end
    local layer = mark_layer(vim.tbl_extend("force", input, { marks = geo.projected, marks_sorted = false }))
    -- Give the winning glyph the complete list of real source lines.
    for row, lanes in pairs(layer.rows) do
      for _, columns in pairs(lanes) do
        for _, cell in pairs(columns) do
          local group = geo.groups[cell.type]
          if group then
            cell.lines = group[row].lines
          end
        end
      end
    end
    return layer
  end

  local function drag_index(win)
    -- A DiffUpdated callback may have invalidated the index between the
    -- press and the first motion. Resolve against the live window.
    local state = window(win)
    local idx = index(state)
    local tick = api.nvim_buf_get_changedtick(state.buf)
    if idx:refresh(tick, api.nvim_buf_line_count(state.buf)) then
      state.layer = nil
    end
    if not idx.total then
      idx:advance(true)
      state.layer = nil
    end
    return idx
  end

  api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = {
      "wrap",
      "wrapcolumn",
      "fold*",
      "diff",
      "tabstop",
      "vartabstop",
      "linebreak",
      "breakindent*",
      "list",
      "listchars",
      "showbreak",
      "conceallevel",
      "display",
      "ambiwidth",
      "breakat",
    },
    callback = function(ev)
      -- Creating the scrollbar float itself sets wrap, list and foldcolumn.
      -- Invalidating its source here would discard every freshly built index.
      local scope = api.nvim_get_option_info2(ev.match, {}).scope
      local current, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
      for win, state in pairs(windows) do
        if scope == "global" or (scope == "buf" and state.buf == buf) or (scope == "win" and win == current) then
          invalidate(win)
          require("scrollbar.scheduler").invalidate_window(win)
        end
      end
    end,
  })
  api.nvim_create_autocmd("SafeState", {
    group = group,
    callback = function()
      local tab = api.nvim_get_current_tabpage()
      for win, state in pairs(windows) do
        if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= state.buf then
          windows[win] = nil
        elseif api.nvim_win_get_tabpage(win) == tab then
          if state.tick ~= api.nvim_buf_get_changedtick(state.buf) or (state.index and state.index:padding_moved()) then
            require("scrollbar.scheduler").invalidate_window(win)
          elseif state.index and state.index:stale() then
            invalidate(win)
            require("scrollbar.scheduler").invalidate_window(win)
          end
        end
      end
    end,
  })

  layout.screen, layout.mark_layer, layout.clear_screen_cache = measure, draw, clear_screen
  ctx.add_cleanup(function()
    alive, windows = false, {}
    if layout.screen == measure then
      layout.screen = screen
    end
    if layout.mark_layer == draw then
      layout.mark_layer = mark_layer
    end
    if layout.clear_screen_cache == clear_screen then
      layout.clear_screen_cache = clear
    end
  end)
  return invalidate, drag_index
end

return M
