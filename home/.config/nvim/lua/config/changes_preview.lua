local M = {}
local api, fn = vim.api, vim.fn
local Patch = require("config.changes_patch")
local ns = api.nvim_create_namespace("changes.preview")
local step = 20

local function valid(s)
  return not s.picker.closed
    and s.picker.reader == s
    and s.picker.preview.item == s.item
    and s.picker.preview.win:valid()
    and s.buf == s.picker.preview.win.buf
end

local function remember(s)
  if s.rows and api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win) == s.buf then
    s.state.view = api.nvim_win_call(s.win, fn.winsaveview)
  end
end

function M.leave(picker)
  local s = picker.reader
  if not s then
    return
  end
  remember(s)
  picker.reader = nil
  for job in pairs(s.jobs) do
    if not job:is_closing() then
      job:kill("sigterm")
    end
  end
  vim.on_key(nil, s.mouse)
  api.nvim_del_augroup_by_id(s.group)
end

function M.clear(picker)
  M.leave(picker)
  picker.reader_states = nil
  picker.reader_cache = nil
end

local function sticky(s)
  if not valid(s) or not s.rows then
    return
  end
  local top = fn.getwininfo(s.win)[1].topline
  local row = s.rows[top]
  local title = row and row.heading or ""
  if title ~= s.title then
    s.title = title
    s.picker.preview:set_title(title)
    s.picker:update_titles()
  end
end

local function short_label(text, width)
  if api.nvim_strwidth(text) > width then
    local name = text:match("([%w_:~]+)%s*%(")
    if name then
      text = name .. "(…)"
    end
  end
  return Snacks.picker.util.truncate(text, math.max(1, width))
end

-- Keep line numbers and controls out of the text that users search and yank.
local function build(s)
  local rows, jumps = {}, {}
  local width = api.nvim_win_get_width(s.win)
  local digits = 1
  local function code(row, label, staged)
    local n = math.max(row.old or 0, row.new or 0)
    digits = math.max(digits, #tostring(n))
    row.heading, row.staged = label, staged
    rows[#rows + 1] = row
  end
  for index, section in ipairs(s.sections) do
    local counts = {}
    if not section.message then
      counts = {
        { " +" .. section.added, "SnacksPickerGitStatusAdded" },
        { " −" .. section.removed .. " ", "SnacksPickerGitStatusDeleted" },
      }
    end
    local prefix = (section.name and section.name .. " · " or "") .. vim.trim(s.item.status) .. "  "
    local room = width - api.nvim_strwidth(prefix) - Snacks.picker.highlight.offset(counts, { char_idx = true }) - 1
    local file = Snacks.picker.util.truncate(s.item.path, math.max(1, room), true)
    rows[#rows + 1] = { text = prefix .. file, banner = counts }
    if section.message then
      for _, line in ipairs(Patch.lines(section.message)) do
        rows[#rows + 1] = { text = line }
      end
    end
    local previous
    for i, part in ipairs(section.hunks) do
      local key = index .. ":" .. part.first
      local gap = s.state.gaps[key] or { up = 0, down = 0 }
      s.state.gaps[key] = gap
      local total = section.lines and math.max(0, part.last - part.first + 1) or 0
      gap.down = math.min(gap.down, total)
      gap.up = math.min(gap.up, total - gap.down)
      local remaining = total - gap.up - gap.down
      local label = part.label and short_label(part.label, width - 6)
      local function heading(row)
        if part.decl then
          local n = row.new or row.target
          if part.old_side then
            n = row.old
          end
          if not n or n <= part.decl or (part.finish and n > part.finish) then
            return nil
          end
        end
        return label
      end
      -- Every gap is numbered in the new snapshot. A deleted function's
      -- declaration belongs to the old snapshot, including earlier edits.
      local decl = part.decl and part.decl - (part.old_side and part.delta or 0)
      local visible = decl and (decl > part.last - gap.up or (decl >= part.first and decl < part.first + gap.down))
      local function context(first, last, upper)
        for n = first, last do
          local row = { text = section.lines[n], sign = " ", new = n, old = n + part.delta, target = n }
          local title = heading(row)
          if upper and (not decl or n < decl) then
            title = previous and previous.heading(row)
          end
          code(row, title, section.staged)
        end
      end
      context(part.first, part.first + gap.down - 1, true)
      if
        remaining > 0
        or (not visible and not part.tail and (i == 1 or not section.lines or part.label ~= previous.label))
      then
        local buttons = {}
        local count = math.min(step, remaining)
        if count > 0 then
          if i > 1 then
            buttons[#buttons + 1] = { dir = "down", text = " ▼ " .. count .. " " }
          end
          if not part.tail then
            buttons[#buttons + 1] = { dir = "up", text = " ▲ " .. count .. " " }
          end
        end
        local x = width
        for b = #buttons, 1, -1 do
          local button = buttons[b]
          button.last = x
          x = x - api.nvim_strwidth(button.text)
          button.first = x + 1
        end
        local signature = part.label ~= nil and not visible
        local caption = visible and "⋯ " .. remaining or part.label or part.header or ""
        local prefix = signature and " 󰊕 " or " "
        local header = {
          text = prefix .. short_label(caption, x - api.nvim_strwidth(prefix) - 1),
          buttons = buttons,
          gap = gap,
          count = count,
          key = key,
          signature = signature,
        }
        rows[#rows + 1] = header
      end
      context(part.last - gap.up + 1, part.last)
      local changed = false
      for _, row in ipairs(part.rows) do
        if row.sign ~= " " and not changed then
          jumps[#jumps + 1] = #rows + 1
        end
        changed = row.sign ~= " "
        code(row, heading(row), section.staged)
      end
      previous = { label = part.label, heading = heading }
    end
  end
  s.rows, s.jumps, s.digits = rows, jumps, digits
end

local function paint(s)
  build(s)
  local buf = s.buf
  local source, text = {}, {}
  for i, row in ipairs(s.rows) do
    text[i] = row.text
    source[i] = row.sign and row.text or row.signature and row.text:gsub("^ 󰊕 ", (" "):rep(#" 󰊕 ")) or ""
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  s.picker.preview:set_lines(text)
  local highlights = {}
  if s.ft ~= "" then
    local ok, marks = pcall(Snacks.picker.highlight.get_highlights, { code = table.concat(source, "\n"), ft = s.ft })
    if ok and marks then
      highlights = marks
    end
  end
  local fmt = " %" .. s.digits .. "s  %" .. s.digits .. "s %s "
  for i, row in ipairs(s.rows) do
    local function mark(col, opts)
      api.nvim_buf_set_extmark(buf, ns, i - 1, col, opts)
    end
    if row.sign then
      local plus, minus = row.sign == "+", row.sign == "-"
      local hl = plus and "ReviewDiffNewLine" or minus and "ReviewDiffOldLine" or nil
      local gutter = plus and "ReviewDiffAdded" or minus and "ReviewDiffRemoved" or "LineNr"
      mark(0, {
        virt_text = { { fmt:format(row.old or "", row.new or "", row.sign), gutter } },
        virt_text_pos = "inline",
        line_hl_group = hl,
      })
      if row.no_newline then
        mark(#row.text, { virt_text = { { "  No newline at end of file", "Comment" } } })
      end
      for _, span in ipairs(row.spans or {}) do
        mark(
          span[1],
          { end_col = span[2], hl_group = plus and "ReviewDiffAddedText" or "ReviewDiffRemoved", priority = 160 }
        )
      end
    elseif row.buttons then
      local controls = {}
      for _, b in ipairs(row.buttons) do
        controls[#controls + 1] = { b.text, "Special" }
      end
      mark(0, {
        line_hl_group = "ReviewDiffFold",
        virt_text = #controls > 0 and controls or nil,
        virt_text_pos = "right_align",
      })
    elseif row.banner then
      mark(0, {
        line_hl_group = "ReviewDiffFold",
        virt_text = #row.banner > 0 and row.banner or nil,
        virt_text_pos = "right_align",
      })
    end
    for _, m in ipairs(highlights[i] or {}) do
      if m.end_col and m.end_col <= #row.text then
        mark(m.col, { end_col = m.end_col, hl_group = m.hl_group, priority = m.priority })
      end
    end
  end
  s.picker.preview:wo({
    wrap = true,
    breakindent = true,
    breakindentopt = "shift:" .. (2 * s.digits + 6),
    showbreak = "",
    scrolloff = 0,
  })
end

function M.expand(picker, dir, lnum)
  local s = picker.reader
  if not s or not valid(s) or not s.rows then
    return
  end
  local view = api.nvim_win_call(s.win, fn.winsaveview)
  local at = lnum or view.lnum
  local row = s.rows[at]
  if dir == "reset" then
    s.state.gaps = {}
  else
    if not row or not row.gap then
      return
    end
    local allowed = false
    for _, b in ipairs(row.buttons) do
      if b.dir == dir then
        allowed = true
      end
    end
    if not allowed then
      return
    end
    row.gap[dir] = row.gap[dir] + row.count
  end
  local old = s.rows
  paint(s)
  -- Keep the divider under the cursor. When it vanishes use the closest
  -- adjacent line. Mouse expansion preserves the independent reading position.
  local function locate(n)
    local target = old[n]
    if not target then
      return 1
    end
    for i, r in ipairs(s.rows) do
      if
        r == target
        or (target.key and r.key == target.key)
        or (target.new and target.new == r.new and target.staged == r.staged)
      then
        return i
      end
    end
    return math.min(n, #s.rows)
  end
  local cursor = locate(view.lnum)
  view.topline = math.max(1, view.topline + cursor - view.lnum)
  view.lnum = cursor
  api.nvim_win_call(s.win, function()
    fn.winrestview(view)
  end)
  sticky(s)
end

function M.jump(picker, direction)
  local s = picker.reader
  if not s or not valid(s) or not s.jumps then
    return
  end
  local pos = api.nvim_win_get_cursor(s.win)[1]
  local count = vim.v.count1
  for i = 1, #s.jumps do
    local line = s.jumps[direction > 0 and i or #s.jumps - i + 1]
    if (line - pos) * direction > 0 then
      count = count - 1
      if count == 0 then
        api.nvim_win_set_cursor(s.win, { line, 0 })
        return
      end
    end
  end
end

function M.line(picker)
  local s = picker.reader
  if not s or not valid(s) or not s.rows then
    return
  end
  local row = s.rows[api.nvim_win_get_cursor(s.win)[1]]
  if row and row.target then
    if row.staged and #s.sections == 2 then
      return Patch.working_line(s.sections[1], row.target)
    end
    return row.target
  end
end

local function attach(s)
  api.nvim_create_autocmd({ "WinScrolled", "CursorMoved" }, {
    group = s.group,
    callback = function()
      if valid(s) then
        remember(s)
        sticky(s)
      end
    end,
  })
  local click, release, drag = vim.keycode("<LeftMouse>"), vim.keycode("<LeftRelease>"), vim.keycode("<LeftDrag>")
  local pressed
  vim.on_key(function(key)
    if pressed and (key == release or key == drag) then
      pressed = key == drag
      return ""
    end
    if key ~= click or not s.rows or not valid(s) then
      return
    end
    local m = fn.getmousepos()
    local row = m.winid == s.win and s.rows[m.line]
    if not row or not row.buttons then
      return
    end
    for _, b in ipairs(row.buttons) do
      if m.wincol >= b.first and m.wincol <= b.last then
        pressed = true
        vim.schedule(function()
          if valid(s) and s.rows[m.line] == row then
            M.expand(s.picker, b.dir, m.line)
          end
        end)
        return ""
      end
    end
  end, s.mouse)
end

local function run(s, cmd, cwd, done)
  local job
  local ok, err = pcall(function()
    job = vim.system(
      cmd,
      { cwd = cwd, text = true, timeout = 15000 },
      vim.schedule_wrap(function(res)
        s.jobs[job] = nil
        if valid(s) then
          done(res.code == 0 and res.stdout or nil, res.stderr)
        end
      end)
    )
    s.jobs[job] = true
  end)
  if not ok then
    done(nil, tostring(err))
  end
end

local function display(s)
  paint(s)
  if s.state.view then
    api.nvim_win_call(s.win, function()
      fn.winrestview(s.state.view)
    end)
  else
    api.nvim_win_set_cursor(s.win, { 1, 0 })
  end
  sticky(s)
end

local function load(s, vcs, ref)
  local item, opts = s.item, s.picker.opts
  local cwd = item.cwd or opts.cwd
  local root = item.scope and item.scope.root or opts.review_root or cwd
  local limit = opts.previewers.file.max_size
  -- Each comparison has a different right side. Staged context and headers
  -- must come from the index even when a working copy is available.
  local parts = { { ref = ref } }
  if not ref and item.status:sub(1, 1) ~= " " and item.status ~= "??" then
    if item.status:sub(2, 2) ~= " " then
      parts = { { name = "Unstaged changes" }, { name = "Staged changes", ref = "--cached" } }
    else
      parts[1].ref = "--cached"
    end
  end
  local remaining = #parts
  for index, part in ipairs(parts) do
    local staged = part.ref == "--cached"
    local function finish(section)
      section.name, section.staged = part.name, staged
      s.sections[index] = section
      remaining = remaining - 1
      if remaining > 0 then
        return
      end
      s.picker.reader_cache = { item = s.item, sections = s.sections }
      display(s)
    end
    local function message(text)
      finish({ hunks = {}, added = 0, removed = 0, message = text })
    end
    local function content(patch)
      local function parse(body)
        if body and (#body > limit or body:find("%z")) then
          body = nil
        end
        if not patch then
          if not body then
            return message("Binary or large file")
          end
          local lines = Patch.lines(body)
          patch = ("--- /dev/null\n+++ %s\n@@ -0,0 +1,%d @@\n"):format(item.path, #lines)
          if #lines > 0 then
            patch = patch .. "+" .. table.concat(lines, "\n+")
          end
        end
        local ok, section = pcall(Patch.section, patch, body, s.ft)
        if not ok then
          return message("Cannot parse diff · " .. tostring(section))
        end
        finish(section)
      end
      if staged then
        if item.status:sub(1, 1) == "D" then
          parse("")
          return
        end
        run(s, { vcs, "show", ":" .. vim.fs.relpath(root, item.file) }, root, parse)
      else
        local stat = vim.uv.fs_lstat(item.file)
        if not stat then
          parse("")
        elseif stat.type == "link" then
          parse(vim.uv.fs_readlink(item.file))
        elseif stat.type == "file" and stat.size <= limit then
          run(s, { "cat", item.file }, cwd, parse)
        else
          parse(nil)
        end
      end
    end
    if item.status == "??" then
      content()
    else
      local cmd = { vcs, "diff", "--no-color", vcs == "git" and "--relative" or "--relative=." }
      vim.list_extend(cmd, vcs == "git" and { "-U6" } or { "-U", "6" })
      if part.ref then
        table.insert(cmd, part.ref)
      end
      vim.list_extend(cmd, { "--", "./" .. item.path })
      run(s, cmd, cwd, function(patch, err)
        if not patch then
          return message(vim.trim(err or "diff failed"))
        end
        if #patch > limit then
          return message("Large diff · press d to open the comparison")
        end
        if not patch:find("\n@@ ") then
          return message(patch ~= "" and vim.trim(patch) or "No text diff for this file")
        end
        content(patch)
      end)
    end
  end
end

function M.show(ctx, vcs, ref)
  local picker, item = ctx.picker, ctx.item
  picker.reader_states = picker.reader_states or {}
  local key = item.file .. "\0" .. (ref or "")
  local state = picker.reader_states[key] or { gaps = {} }
  picker.reader_states[key] = state
  ctx.preview:reset()
  local s = {
    picker = picker,
    item = item,
    win = ctx.win,
    buf = ctx.preview:scratch(),
    state = state,
    sections = {},
    jobs = {},
    ft = vim.filetype.match({ filename = item.file }) or "",
    group = api.nvim_create_augroup("ChangesPreview" .. ctx.win, { clear = true }),
    mouse = api.nvim_create_namespace("changes.mouse." .. ctx.win),
  }
  picker.reader = s
  ctx.preview:set_lines({ "Loading diff…" })
  attach(s)
  -- Snacks rebuilds the preview on resize. Reuse the parsed snapshots for
  -- this selection only, so large files do not accumulate as we browse.
  local cached = picker.reader_cache
  if cached and cached.item == item then
    s.sections = cached.sections
    display(s)
  else
    picker.reader_cache = nil
    load(s, vcs, ref)
  end
end

return M
