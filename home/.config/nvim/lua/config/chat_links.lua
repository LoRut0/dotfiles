local M = {}
local api = vim.api
local states = {}
local links_ns = api.nvim_create_namespace("chat-link-targets")
local style_ns = api.nvim_create_namespace("chat-link-style")
local lookaround = 16

local function highlights()
  -- Keep the terminal's foreground/background, especially on selected menu rows.
  api.nvim_set_hl(0, "CodexChatLink", { underline = true, default = true })
end
highlights()
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("CodexChatLinksHighlights", { clear = true }),
  callback = highlights,
})

local function parse(text)
  if not text:find("[:#%c]") then
    return text
  end
  local start = text:gsub("(%#L%d+C?%d*)%-L%d+C?%d*$", "%1")
  start = start:gsub("(:%d+)–%d+:?%d*$", "%1"):gsub("(:%d+)%-%d+:?%d*$", "%1")
  local path, row, col = start:match("^(.-)#L(%d+)C?(%d*)$")
  if not path then
    path, row, col = start:match("^(.-):(%d+):(%d+)$")
  end
  if not path then
    path, row = start:match("^(.-):(%d+)$")
  end
  path = path or text
  if path:match("^vscode://file/") then
    path = path:gsub("^vscode://file/", "file:///")
  end
  if path:match("^file:///") then
    path = vim.uri_to_fname(path)
  elseif path:match("^%a[%w+.-]*:") then
    return
  end
  if path:find("[%c]") then
    return
  end
  return path, tonumber(row), tonumber(col)
end

-- Keep filesystem results for one highlight, click or picker operation.
-- A new operation sees file moves and changes to the active workspace.
local function context(state)
  return { cwd = state.cwd, paths = {}, cache = {} }
end

local function search_roots(ctx)
  if not ctx.roots then
    ctx.roots = require("config.workspace").roots()
    local repo = require("config.arcadia").find_root(ctx.cwd) or vim.fs.root(ctx.cwd, ".git")
    if repo and not vim.tbl_contains(ctx.roots, repo) then
      ctx.roots[#ctx.roots + 1] = repo
    end
  end
  return ctx.roots
end

local function resolve_path(path, ctx)
  if ctx.paths[path] then
    return ctx.paths[path]
  end
  local files, seen = {}, {}
  ctx.paths[path] = files
  local function check(candidate)
    local stat = vim.uv.fs_stat(candidate)
    if not stat or (stat.type ~= "file" and stat.type ~= "directory") then
      return
    end
    local real = vim.uv.fs_realpath(candidate) or candidate
    if not seen[real] then
      seen[real] = true
      files[#files + 1] = { path = real, dir = stat.type == "directory" }
    end
  end
  if vim.startswith(path, "/") then
    check(path)
  else
    check(vim.fs.joinpath(ctx.cwd, path))
    if #files == 0 then
      for _, root in ipairs(search_roots(ctx)) do
        if root ~= ctx.cwd then
          check(vim.fs.joinpath(root, path))
        end
      end
    end
  end
  return files
end

local function resolve(text, ctx)
  if ctx.cache[text] then
    return ctx.cache[text]
  end
  local matches = {}
  ctx.cache[text] = matches
  local path, line, col = parse(text)
  if path and path ~= "" then
    for _, file in ipairs(resolve_path(vim.fs.normalize(path, { expand_env = false }), ctx)) do
      matches[#matches + 1] = { path = file.path, line = line, col = col, dir = file.dir }
    end
  end
  return matches
end

local function label(item)
  return item.path .. (item.line and ":" .. item.line or "") .. (item.col and ":" .. item.col or "")
end

local function open(item, split)
  if not vim.uv.fs_stat(item.path) then
    return vim.notify("Missing path: " .. item.path)
  end
  local win = require("snacks.picker.core.main").new():get()
  local buf = win and vim.bo[api.nvim_win_get_buf(win)]
  -- The startup dashboard is a nofile buffer in the editor's main window.
  local dashboard = buf and buf.filetype == "snacks_dashboard" and api.nvim_win_get_config(win).relative == ""
  if win and (buf.buftype == "" or dashboard) and not vim.wo[win].diff then
    api.nvim_set_current_win(win)
    if split == "vsplit" then
      vim.cmd.vnew()
    elseif split == "split" then
      vim.cmd.new()
    end
  else
    vim.cmd("leftabove vnew")
  end
  if item.dir then
    return require("config.workspace").reveal_directory(item.path)
  end
  vim.cmd.edit({ args = { item.path }, magic = { file = false, bar = false } })
  if item.line then
    local row = math.max(1, math.min(item.line, api.nvim_buf_line_count(0)))
    local line = api.nvim_buf_get_lines(0, row - 1, row, false)[1]
    local col = vim.fn.byteidx(line, math.max(0, (item.col or 1) - 1))
    api.nvim_win_set_cursor(0, { row, col < 0 and #line or col })
    vim.cmd("normal! zvzz")
  end
end

function M.open_file(item, split)
  assert(vim.fn.filereadable(item.path) == 1, "Missing file: " .. item.path)
  open(item, split)
end

local function choose(items, title)
  Snacks.picker.select(items, { prompt = title, format_item = label }, function(item)
    if item then
      open(item)
    end
  end)
end

local function open_matches(items)
  if #items == 1 then
    open(items[1])
  elseif #items > 1 then
    choose(items, "Choose file path")
  end
end

---Open a local reference supplied by a chat or another terminal integration.
---@param target string
---@param cwd string Source session's working directory
function M.open(target, cwd)
  local items = resolve(target, context({ cwd = cwd }))
  if #items == 0 then
    return vim.notify("Missing path: " .. target)
  end
  open_matches(items)
end

-- Associate byte spans with targets. Delimited paths can contain spaces.
local function scan(text, ctx, emit)
  -- Bare paths need an internal dot, a path marker or an uppercase name.
  -- Most chat lines are prose with a final period.
  if not text:find('[/#:("`]') and not text:find("%.%S") and not text:find("%u[%u%d_]") then
    return
  end
  local occupied
  local function match(pattern, delimiter)
    if delimiter and not text:find(delimiter, 1, true) then
      return
    end
    local offset = 1
    while true do
      local first, last, target = text:find(pattern, offset)
      if not first then
        break
      end
      offset = last + 1
      if delimiter then
        first, last = first + 1, last - 1
      elseif target:sub(-1):find("[.,;!?]") then
        target = target:match("^(.*[^.,;!?])") or ""
        last = first + #target - 1
      end
      if
        (not occupied or not occupied[first]) and (delimiter or target:find("[/%.#:]") or target:match("^%u[%u%d_]+$"))
      then
        local items = resolve(target, ctx)
        if #items > 0 then
          -- The final pass visits disjoint bare tokens in order.
          if delimiter then
            occupied = occupied or {}
            for i = first, last do
              occupied[i] = true
            end
          end
          emit(first - 1, last, items)
        end
      end
    end
  end
  match("%(([^()]+)%)", "(")
  match("`([^`]+)`", "`")
  match('"([^"]+)"', '"')
  match("([^%s%[%](){}`<>\"']+)")
end

local function can_wrap(line, width)
  -- Codex also wraps at path separators and hyphens before the right margin.
  -- Joining is speculative: only a resolved target spanning the rows wins over
  -- the individual fragments below.
  local tail = line:sub(-1)
  if tail:match("%s") then
    return false
  end
  if tail == "-" or tail == "/" then
    return true
  end
  if not line:find("[^ -~]") then
    return #line >= width - 1
  end
  return vim.fn.strdisplaywidth(line) >= width - 1
end

-- A directory prefix or a relative suffix may resolve on its own too.
-- Both clicks and the picker prefer the complete wrapped target.
local function scan_wrapped(lines, first, text, parts, ctx, emit)
  local matches = {}
  for _, p in ipairs(parts) do
    scan(lines[p.row - first + 1], ctx, function(a, b, items)
      matches[#matches + 1] = { row = p.row, first = a, last = b, items = items }
    end)
  end
  scan(text, ctx, function(a, b, items)
    local joined = {}
    for j, p in ipairs(parts) do
      local lo = math.max(a, p.offset)
      local hi = math.min(b, parts[j + 1] and parts[j + 1].offset or #text)
      if hi > lo then
        joined[#joined + 1] = {
          row = p.row,
          first = lo - p.offset + p.indent,
          last = hi - p.offset + p.indent,
          items = items,
        }
      end
    end
    if #joined < 2 then
      return
    end
    matches = vim.tbl_filter(function(match)
      for _, span in ipairs(joined) do
        if match.row == span.row and match.first < span.last and span.first < match.last then
          return false
        end
      end
      return true
    end, matches)
    vim.list_extend(matches, joined)
  end)
  for _, match in ipairs(matches) do
    emit(match.row, match.first, match.last, match.items)
  end
end

local function visit(buf, first, last, ctx, emit, only_row)
  local state = states[buf]
  local lines = api.nvim_buf_get_lines(buf, first, last, false)
  local limit = only_row and only_row - first + 1 or #lines
  if only_row and not lines[limit] then
    return
  end
  local i = 1
  while i <= limit do
    local text = lines[i]
    local row = first + i - 1
    local parts
    while i < #lines and #text <= 8192 and can_wrap(lines[i], state.width) and lines[i + 1]:match("%S") do
      parts = parts or { { row = row, offset = 0, indent = 0 } }
      i = i + 1
      local part = lines[i]
      local indent = #part:match("^%s*")
      parts[#parts + 1] = { row = first + i - 1, offset = #text, indent = indent }
      text = text .. part:sub(indent + 1)
    end
    -- A click needs only the logical line that contains its screen row.
    if not only_row or i >= limit then
      if parts then
        scan_wrapped(lines, first, text, parts, ctx, emit)
      else
        scan(text, ctx, function(a, b, items)
          emit(row, a, b, items)
        end)
      end
    end
    i = i + 1
  end
  if not next(state.targets) then
    return
  end
  local mark_start = { only_row or first, 0 }
  local mark_end = only_row and { only_row, -1 } or { last, 0 }
  for _, mark in
    ipairs(api.nvim_buf_get_extmarks(buf, links_ns, mark_start, mark_end, { details = true, overlap = true }))
  do
    local saved = state.targets[mark[1]]
    local row, a, b = mark[2], mark[3], mark[4].end_col
    if saved and b and lines[row - first + 1] and lines[row - first + 1]:sub(a + 1, b) == saved.label then
      local items = resolve(saved.url, ctx)
      if #items > 0 then
        emit(row, a, b, items)
      end
    end
  end
end

local function follow(buf, row, col)
  if states[buf].passthrough and states[buf].passthrough() then
    return
  end
  local found
  visit(
    buf,
    math.max(0, row - lookaround),
    math.min(api.nvim_buf_line_count(buf), row + lookaround + 1),
    context(states[buf]),
    function(r, a, b, items)
      if r == row and a <= col and col < b then
        found = items
      end
    end,
    row
  )
  if found then
    open_matches(found)
  end
end

function M.pick(buf)
  if not states[buf] then
    return vim.notify("Open a Codex chat first")
  end
  local latest = {}
  local sequence = 0
  visit(buf, 0, api.nvim_buf_line_count(buf), context(states[buf]), function(row, col, _, matches)
    for _, item in ipairs(matches) do
      local key = label(item)
      local prev = latest[key]
      if not prev or row > prev.row or row == prev.row and col > prev.col then
        sequence = sequence + 1
        latest[key] = { row = row, col = col, item = item, order = sequence }
      end
    end
  end)
  local entries = vim.tbl_values(latest)
  table.sort(entries, function(a, b)
    if a.row ~= b.row then
      return a.row > b.row
    end
    if a.col ~= b.col then
      return a.col > b.col
    end
    return a.order < b.order
  end)
  local items = {}
  for _, entry in ipairs(entries) do
    items[#items + 1] = entry.item
  end
  if #items == 0 then
    return vim.notify("No local links in this chat")
  end
  choose(items, "Chat links")
end

-- OSC 8 cursor positions use display cells; extmarks use byte offsets.
local function byte_range(line, first, last)
  if not first and not last then
    return 0, #line
  end
  if not line:find("[^ -~]") then
    return math.max(0, math.min(first or 0, #line)), math.max(0, math.min(last or #line, #line))
  end
  local chars = vim.fn.split(line, "\\zs")
  local i, width, offset = 1, 0, 0
  local function advance(cell)
    while width < cell and chars[i] do
      width = width + vim.fn.strdisplaywidth(chars[i], width)
      offset = offset + #chars[i]
      i = i + 1
    end
    return offset
  end
  local a = first and advance(first) or 0
  local b = last and advance(last) or #line
  return a, b
end

function M.attach(buf, cwd, passthrough)
  local state = { cwd = cwd or vim.fn.getcwd(), width = api.nvim_win_get_width(0), targets = {} }
  state.passthrough = passthrough
  states[buf] = state
  vim.keymap.set("n", "gf", function()
    local pos = api.nvim_win_get_cursor(0)
    follow(buf, pos[1] - 1, pos[2])
  end, { buffer = buf, desc = "Open chat link" })
  local pending
  api.nvim_create_autocmd("TermRequest", {
    buffer = buf,
    callback = function(ev)
      local url = ev.data.sequence:match("^\027%]8;[^;]*;(.*)$")
      if url == nil then
        return
      end
      local pos = ev.data.cursor
      local start = pending
      pending = url ~= "" and parse(url) and { url = url, row = pos[1], col = pos[2] } or nil
      if not start or start.row < 1 or pos[1] < start.row then
        return
      end
      vim.defer_fn(function()
        if not states[buf] then
          return
        end
        local lines = api.nvim_buf_get_lines(buf, start.row - 1, pos[1], false)
        for i, line in ipairs(lines) do
          local row = start.row + i - 1
          local a, b = byte_range(line, row == start.row and start.col, row == pos[1] and pos[2])
          if b > a then
            -- A terminal can repaint the same linked cells on every frame.
            for _, mark in
              ipairs(api.nvim_buf_get_extmarks(buf, links_ns, { row - 1, a }, { row - 1, b - 1 }, { overlap = true }))
            do
              api.nvim_buf_del_extmark(buf, links_ns, mark[1])
              state.targets[mark[1]] = nil
            end
            local id = api.nvim_buf_set_extmark(buf, links_ns, row - 1, a, { end_col = b })
            state.targets[id] = { url = start.url, label = line:sub(a + 1, b) }
          end
        end
      end, 25)
    end,
  })
  local queued = false
  local function refresh()
    if queued then
      return
    end
    queued = true
    vim.defer_fn(function()
      queued = false
      if not states[buf] then
        return
      end
      api.nvim_buf_clear_namespace(buf, style_ns, 0, -1)
      if passthrough and passthrough() then
        return
      end
      local views = vim.b[buf].codex_chat_views or { vim.fn.bufwinid(buf) }
      local ctx = context(state)
      for _, win in ipairs(views) do
        if win > 0 and api.nvim_win_is_valid(win) then
          state.width = api.nvim_win_get_width(win)
          local view = vim.fn.getwininfo(win)[1]
          local first = math.max(0, view.topline - lookaround - 1)
          local last = math.min(api.nvim_buf_line_count(buf), view.botline + lookaround)
          visit(buf, first, last, ctx, function(row, a, b)
            api.nvim_buf_set_extmark(buf, style_ns, row, a, { end_col = b, hl_group = "CodexChatLink" })
          end)
        end
      end
    end, 100)
  end
  api.nvim_buf_attach(buf, false, { on_lines = refresh })
  api.nvim_create_autocmd({ "WinScrolled", "BufWinEnter" }, { buffer = buf, callback = refresh })
  local click, drag, release = vim.keycode("<LeftMouse>"), vim.keycode("<LeftDrag>"), vim.keycode("<LeftRelease>")
  local press
  local ns = api.nvim_create_namespace("chat-link-mouse-" .. buf)
  vim.on_key(function(key)
    if (passthrough and passthrough()) or key == drag then
      press = nil
      return
    end
    if key ~= click and key ~= release then
      return
    end
    local mouse = vim.fn.getmousepos()
    local prev = press
    press = nil
    if mouse.winid == 0 or api.nvim_win_get_buf(mouse.winid) ~= buf or mouse.line == 0 then
      return
    end
    if key == click then
      press = mouse
    elseif prev and prev.line == mouse.line and prev.column == mouse.column then
      vim.schedule(function()
        if states[buf] then
          follow(buf, mouse.line - 1, mouse.column - 1)
        end
      end)
    end
    if vim.tbl_contains(vim.b[buf].codex_chat_views or {}, mouse.winid) then
      return ""
    end
  end, ns)
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      states[buf] = nil
      vim.on_key(nil, ns)
    end,
  })
  refresh()
end

return M
