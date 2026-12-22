local api, fn = vim.api, vim.fn
local screen_rows = require("config.screen_rows")
local geometry = require("config.scrollbar.geometry")
local shared = require("scrollbar.shared.mouse")
local M = {}

local function position(index, top, height)
  local first, start = index:locate(top)
  local middle = top + math.floor(height / 2)
  local line, anchor = index:locate(middle)
  if anchor >= top + height then
    line, anchor = first, start
  end
  local view = screen_rows.cursor(line, middle - anchor)
  view.topline = first
  view.topfill = math.min(height - 1, math.max(0, start - top))
  view.skipcol = vim.wo.smoothscroll and screen_rows.skip_columns(first, top - start) or 0
  fn.winrestview(view)
  return view
end

local function scroll(drag_index, win, top, height)
  return api.nvim_win_call(win, function()
    local index = drag_index(win)
    local view = position(index, top, height)
    if vim.wo.diff then
      return index:in_gap(view, top, height)
    end
    -- Reserving two columns can add a wrap to each newly visible line.
    -- Measure the padded last page before anchoring it to the bottom.
    if vim.wo.wrap and top > 0 and top + height >= index.total then
      local padding = require("scrollbar.wrap_padding")
      local pad = padding.states[win]
      if pad then
        padding.apply(win, pad.covered, pad.text_width)
        if index:padding_moved() then
          index = drag_index(win)
          position(index, math.max(0, index.total - height), height)
        end
      end
    end
  end)
end

function M.attach(ctx, drag_index, bound_peer)
  -- Reuse the pinned plugin's buffer-local mappings, focus restoration,
  -- window validation and cancellation. Only change what a drag means.
  local core
  local alive = true
  local function start(state, row, col)
    local hit = state.hitmap[row + 1] and state.hitmap[row + 1][col]
    local handle = state.handle
    if not hit or not handle then
      return
    end
    local size = handle.last_row - handle.first_row + 1
    return {
      source_win = state.source_win,
      source_buf = state.source_buf,
      source_kind = state.source_kind,
      float_win = state.float_win,
      float_buf = state.float_buf,
      sides = state.sides,
      held = true,
      hit = hit,
      height = state.height,
      size = size,
      total = state.geometry.total_extent,
      row = row,
      last = row,
      top = state.geometry.viewport_start,
      tick = api.nvim_buf_get_changedtick(state.source_buf),
      view = api.nvim_win_call(state.source_win, fn.winsaveview),
      grab = hit.thumb and row - handle.first_row or (size - 1) / 2,
    }
  end

  local function move(current, release)
    local state = core.interaction_state(current)
    if not state then
      core.cancel()
      return
    end
    if
      current.cancelled
      or state.height ~= current.height
      or screen_rows.height(current.source_win) ~= current.height
      or current.tick ~= api.nvim_buf_get_changedtick(current.source_buf)
    then
      -- Consume the matching release in the float. Returning focus on
      -- LeftDrag would turn that release into a click in the editor.
      current.cancelled, current.gap_peer = true, nil
      return
    end
    local _, row = shared.mouse_position(current.float_win, current.sides)
    local hit = current.hit
    if row ~= current.row then
      current.dragging = true
    end
    if release and not current.dragging and hit.line then
      return core.navigate(current, hit.line)
    end
    if current.size >= current.height or (not hit.thumb and hit.line) then
      return
    end
    local total = geometry.measuring(current.source_win) and drag_index(current.source_win).total
      or state.geometry.total_extent
    if current.dragging then
      if current.last == row and current.total == total then
        return
      end
    elseif not release or hit.thumb then
      return
    end
    current.last, current.total = row, total
    local win = current.source_win
    local reset = row == current.row and hit.thumb
    local top = reset and current.top
      or geometry.scroll_top(row - current.grab, current.height, current.size, current.total)
    local peer = vim.wo[win].diff and require("config.diff_view").scroll_to(win, top)
    current.gap_peer = nil
    if not peer then
      local blank = scroll(drag_index, win, top, current.height)
      peer = vim.wo[win].diff and bound_peer(win)
      if peer then
        scroll(drag_index, peer, top, screen_rows.height(peer))
        if blank then
          current.gap_peer = peer
        end
      end
    end
    if reset then
      api.nvim_win_call(win, function()
        fn.winrestview(current.view)
      end)
    end
    if peer then
      require("scrollbar.scheduler").invalidate_window(peer)
    end
    core.invalidate(current)
  end

  local function release(current)
    move(current, true)
    local peer = current.gap_peer
    if not peer or not core.interaction_state(current) or not shared.valid_window(peer) then
      return
    end
    -- Returning focus to the blank side of a native diff makes Neovim
    -- scroll its peer to a real line. Preserve the chosen row in the pane
    -- that actually has text, without changing either binding.
    local buf = api.nvim_win_get_buf(peer)
    local tick = api.nvim_buf_get_changedtick(buf)
    local view = api.nvim_win_call(peer, fn.winsaveview)
    vim.schedule(function()
      if
        alive
        and api.nvim_get_current_win() == current.source_win
        and shared.valid_source(current)
        and current.tick == api.nvim_buf_get_changedtick(current.source_buf)
        and bound_peer(current.source_win) == peer
        and api.nvim_win_get_buf(peer) == buf
        and api.nvim_buf_get_changedtick(buf) == tick
      then
        api.nvim_win_call(peer, function()
          fn.winrestview(view)
        end)
        require("scrollbar.scheduler").invalidate_window(peer)
        core.invalidate(current)
      end
    end)
  end

  local function pressed(current, active, value)
    if active and current.hit.thumb then
      active.renderer.set_handle_pressed(current.float_win, value)
    end
  end
  core = shared.new({
    name = "ReviewScrollbarMouse",
    renderer = "scrollbar.renderer",
    scheduler = "scrollbar.scheduler",
    start = start,
    on_press = function(current, _, active)
      pressed(current, active, true)
    end,
    drag = function(current)
      move(current, false)
    end,
    release = release,
    on_finish = function(current, active)
      pressed(current, active, false)
    end,
  })
  require("scrollbar.mouse").dispose()
  ctx.add_cleanup(function()
    alive = false
    core.dispose()
  end)
  core.setup()
end

return M
