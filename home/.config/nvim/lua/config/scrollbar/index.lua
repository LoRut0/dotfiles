-- Sparse display-row index for ordinary windows and native diffs. The total
-- can equal the line count even with closed folds, wrapping and virtual lines.
-- Use actual heights in both directions. All offsets here are zero-based.
local api, fn = vim.api, vim.fn
local screen_rows = require("config.screen_rows")
local Index = {}
Index.__index = Index
Index.budget_ns = 2 * 1e6
local stride = 256
local idle_interval_ns = 200 * 1e6
local bounded = fn.has("nvim-0.12") == 1

local function find(blocks, key, value)
  local lo, hi = 1, #blocks
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if blocks[mid][key] <= value then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return lo
end

-- From the first text row to the next text row. Neovim includes filler
-- above the destination line. Omitting end_row includes trailing filler.
local function span(win, first, stop)
  if first == stop then
    return 0
  end
  local opts = { start_row = first, start_vcol = 0 }
  if stop then
    opts.end_row, opts.end_vcol = stop, 0
  end
  return api.nvim_win_text_height(win, opts).all
end

local function height(self, i)
  local next_block = self.blocks[i + 1]
  return span(self.win, self.blocks[i].line, next_block and next_block.line)
end

local function rebase(self)
  local top = api.nvim_win_text_height(self.win, { end_row = 0, end_vcol = 0 }).all
  for i, block in ipairs(self.blocks) do
    block.top = top
    block.height = block.height or height(self, i)
    top = top + block.height
  end
  self.total = top
end

-- New Git hunks can arrive while a file is opening or shortly afterwards.
-- Memoize the requested offsets during the block scan, splitting the span
-- at each marked line instead of walking the block twice.
function Index:queue_mark(line)
  local i = find(self.blocks, "line", line)
  local block = self.blocks[i]
  local key = line - block.line
  local known = block.marks and block.marks[key]
  if not known then
    block.queued = block.queued or {}
    block.queued[key] = true
    self.next_block = math.min(self.next_block or i, i)
  end
  if not self.total then
    return line
  end
  if known then
    return block.top + known.top
  end
  local stop = self.blocks[i + 1] and self.blocks[i + 1].line or self.count
  return block.top + math.floor(key * block.height / (stop - block.line))
end

local function measure_marks(self, i, block)
  local first, top = block.line, 0
  local marks = block.marks or {}
  for key = 0, stride - 1 do
    if block.queued[key] or marks[key] then
      local line = block.line + key
      top, first = top + span(self.win, first, line), line
      marks[key] = { top = top }
    end
  end
  block.marks, block.queued, block.previous = marks, nil, nil
  local stop = self.blocks[i + 1] and self.blocks[i + 1].line
  return top + span(self.win, first, stop)
end

-- A large wrapped file can take hundreds of milliseconds to measure. Keep
-- the partial results private until we can publish every prefix together.
-- A mouse interaction that needs exact positions can finish the same work.
function Index:advance(immediate)
  local deadline = vim.uv.hrtime() + Index.budget_ns
  for i = self.next_block, #self.blocks do
    local block = self.blocks[i]
    if not block.height or block.queued then
      block.height = block.queued and measure_marks(self, i, block) or height(self, i)
      if not immediate and i < #self.blocks and vim.uv.hrtime() >= deadline then
        self.next_block = i + 1
        return false
      end
    end
  end
  self.next_block = nil
  rebase(self)
  return true
end

-- Multiple edits before the next render leave an unchanged prefix and
-- suffix. Keep the measurements in both, shifting the suffix by the delta.
function Index:edit(first, last, updated)
  self.first = math.min(self.first or self.count, first)
  self.tail = math.min(self.tail or self.count, self.count - last)
  self.count = self.count + updated - last
end

local function splice(self)
  local old, blocks = self.blocks, {}
  local from = find(old, "line", self.first - 1)
  local delta = self.count - self.measured
  local after = find(old, "line", self.measured - self.tail) + 1
  -- Blend the next block into a structural edit, otherwise a sequence of
  -- single-line insertions would leave a series of single-line blocks.
  if delta ~= 0 and old[after] then
    after = after + 1
  end
  local stop = old[after] and old[after].line + delta or self.count
  for i = 1, from - 1 do
    blocks[i] = old[i]
  end
  local length = stop - old[from].line
  local step = math.ceil(length / math.max(1, math.ceil(length / stride)))
  for line = old[from].line, stop - 1, math.max(1, step) do
    blocks[#blocks + 1] = { line = line }
  end
  for i = after, #old do
    old[i].line = old[i].line + delta
    blocks[#blocks + 1] = old[i]
  end
  self.blocks, self.measured, self.first, self.tail = blocks, self.count, nil, nil
end

-- Only decorations need memoized positions. Store offsets relative to the
-- block so a change above it never forces another walk through its text.
local function text_height(win, line)
  return api.nvim_win_text_height(win, { start_row = line, start_vcol = 0, end_row = line }).all
end

function Index:mark(line, range)
  local block = self.blocks[find(self.blocks, "line", line)]
  local key = line - block.line
  block.marks = block.marks or {}
  local mark = block.marks[key]
  if not mark then
    -- Provider runs are line-sorted. Extend the previous lookup when possible.
    local previous = block.previous
    local start = previous and previous < key and previous or 0
    local top = start > 0 and block.marks[start].top or 0
    mark = { top = top + span(self.win, block.line + start, line) }
    block.marks[key] = mark
  end
  block.previous = key
  if range and not mark.height then
    mark.height = text_height(self.win, line)
  end
  return block.top + mark.top, range and mark.height
end

local function marks_moved(win, block)
  if not block.marks then
    return false
  end
  local first, top = block.line, 0
  for key = 0, stride - 1 do
    local mark = block.marks[key]
    if mark then
      local line = block.line + key
      top, first = top + span(win, first, line), line
      if top ~= mark.top or (mark.height and mark.height ~= text_height(win, line)) then
        return true
      end
    end
  end
  return false
end

-- The pinned plugin reserves its two right columns with inline extmarks
-- near the viewport. Moving those pads can change height without an edit.
local function padding(self)
  local pad = require("scrollbar.wrap_padding").states[self.win]
  if pad and pad.width_count > 0 and pad.first > 0 then
    return pad.first - 1, pad.last - 1, pad.revision
  end
end

-- An edit without a line-count change and a shift of the padding can
-- leave every display position unchanged. Preserve the mark layer then.
function Index:refresh(tick, count)
  local first, last, revision = padding(self)
  local moved = first ~= self.pad_start or last ~= self.pad_end or revision ~= self.pad_revision
  if self.tick == tick and self.count == count and not self.first and not moved then
    return false
  end

  local dirty, changed = {}, false
  local function include(a, b)
    if a then
      for i = find(self.blocks, "line", a), find(self.blocks, "line", b) do
        dirty[i] = true
      end
    end
  end
  if self.count ~= count or (self.tick ~= tick and not self.first) then
    -- First render, reload, or a missed edit notification.
    self.blocks, self.count, self.measured = { { line = 0 } }, count, count
    self.first, self.tail = 0, 0
    self.total = nil
  end
  if self.first then
    if self.total and self.measured == count then
      include(self.first - 1, count - self.tail)
      self.first, self.tail = nil, nil
    else
      splice(self)
      changed = true
    end
  end
  self.tick = tick
  if moved then
    include(self.pad_start, self.pad_end)
    include(first, last)
    self.pad_start, self.pad_end, self.pad_revision = first, last, revision
  end
  for i in pairs(dirty) do
    local block = self.blocks[i]
    local rows = height(self, i)
    if block.height ~= rows or marks_moved(self.win, block) then
      block.height, block.marks, block.previous = rows, nil, nil
      changed = true
    end
  end
  if changed then
    if self.incremental and not self.total then
      self.next_block = 1
      self:advance()
    else
      rebase(self)
    end
  end
  return changed
end

-- A scroll or an opened fold can move the padding before the next
-- render. Refresh those ranges without discarding the whole index.
function Index:padding_moved()
  local first, last, revision = padding(self)
  return first ~= self.pad_start or last ~= self.pad_end or revision ~= self.pad_revision
end

-- Fold commands may emit neither OptionSet nor WinScrolled. Check the
-- viewport and rotate one more bounded probe for changes outside it.
function Index:stale()
  if self.first or not self.total then
    return false
  end
  local info = fn.getwininfo(self.win)[1]
  -- Timers, cursor blinking and background plugins all cause SafeState.
  -- Always check a changed viewport, but limit probes of an idle window.
  -- At EOF the same last line can shift up or down when folds change.
  local last_row = info.botline == self.count and fn.screenpos(self.win, self.count, 1).row
  local now = vim.uv.hrtime()
  local same = self.topline == info.topline and self.botline == info.botline and last_row == self.last_row
  if same and now < self.next_probe then
    return false
  end
  self.next_probe = now + idle_interval_ns
  self.last_row = last_row
  local i = find(self.blocks, "line", info.topline - 1)
  local j = find(self.blocks, "line", info.botline - 1)
  local cursor = find(self.blocks, "line", api.nvim_win_get_cursor(self.win)[1] - 1)
  local probe = (self.probe or 0) % #self.blocks + 1
  self.probe = probe
  local probes = { [i] = true, [j] = true, [cursor] = true, [probe] = true }
  for k in pairs(probes) do
    if height(self, k) ~= self.blocks[k].height then
      return true
    end
  end
  if api.nvim_win_text_height(self.win, { end_row = 0, end_vcol = 0 }).all ~= self.blocks[1].top then
    return true
  end
  -- Two folds of the same size can trade places inside one block.
  local moved = self.topline == info.topline and self.botline ~= info.botline
  self.topline, self.botline = info.topline, info.botline
  return moved and (marks_moved(self.win, self.blocks[i]) or (i ~= j and marks_moved(self.win, self.blocks[j])))
end

function Index:offset(line)
  local block = self.blocks[find(self.blocks, "line", line)]
  return block.top + span(self.win, block.line, line)
end

function Index:view()
  local view = api.nvim_win_call(self.win, fn.winsaveview)
  return screen_rows.view_top(self.win, self:offset(view.topline - 1), view), view
end

function Index:in_gap(view, position, height)
  local line = view.topline - 1
  local start = self:offset(line)
  if view.lnum == self.count and position >= self:offset(self.count - 1) + text_height(self.win, self.count - 1) then
    return true
  end
  if position + height > start then
    return false
  end
  local fill = api.nvim_win_text_height(self.win, { start_row = line, end_row = line, end_vcol = 0 }).all
  return position >= start - fill
end

-- Called in the source window. A position in filler belongs to the
-- following line, a position inside a closed fold to its first line.
function Index:locate(offset)
  local i = find(self.blocks, "top", offset)
  local block = self.blocks[i]
  local line = block.line
  if bounded then
    line = api.nvim_win_text_height(self.win, {
      start_row = line,
      start_vcol = 0,
      max_height = math.max(1, offset - block.top + 1),
    }).end_row
  else
    local hi = self.blocks[i + 1] and self.blocks[i + 1].line or self.count - 1
    while line < hi do
      local mid = math.floor((line + hi) / 2)
      local bottom = api.nvim_win_text_height(self.win, {
        start_row = block.line,
        start_vcol = 0,
        end_row = mid,
      }).all
      if block.top + bottom <= offset then
        line = mid + 1
      else
        hi = mid
      end
    end
  end
  local first = fn.foldclosed(line + 1)
  if first >= 1 then
    line = first - 1
  end
  return line + 1, self:offset(line)
end

function Index.new(win, incremental)
  local info = fn.getwininfo(win)[1]
  return setmetatable({
    win = win,
    incremental = incremental,
    topline = info.topline,
    botline = info.botline,
    next_probe = 0,
  }, Index)
end

return Index
