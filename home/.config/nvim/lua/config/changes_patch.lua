-- Only changed and explicitly expanded lines become preview rows. Line numbers
-- here always refer to the corresponding snapshot, never to the preview buffer.
local M = {}

local function functions(text, ft)
  local lang = vim.treesitter.language.get_lang(ft)
  if not lang then
    return
  end
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not ok or not parser then
    return
  end
  local tree = parser:parse()[1]
  if not tree then
    return
  end
  return function(row, code)
    local col = #(code:match("^%s*"))
    local node = tree:root():named_descendant_for_range(row - 1, col, row - 1, col)
    while node do
      local kind = node:type()
      if
        kind:match("function_definition")
        or kind:match("function_declaration")
        or kind:match("method_definition")
        or kind == "function_item"
        or kind == "method_declaration"
        or kind == "method"
      then
        local body = node:field("body")[1]
        local first, _, start = node:start()
        local last = node:end_()
        local _, _, stop = (body or node):start()
        if body and stop > start then
          local label = vim.trim(text:sub(start + 1, stop):gsub("%s+", " "))
          return label .. (text:sub(stop + 1, stop + 1) == "{" and " {" or ""), first + 1, last + 1
        end
        return vim.treesitter.get_node_text(node, text):match("^[^\n]+"), first + 1, last + 1
      end
      node = node:parent()
    end
  end
end

-- Diff characters, then translate their positions back into byte columns for
-- extmarks. Keep very long generated lines out of the character diff.
local function inline(a, b)
  if #a.text + #b.text > 2000 then
    return
  end
  local function chars(row)
    local list = vim.fn.split(row.text, "\\zs")
    local offsets = { 0 }
    for _, c in ipairs(list) do
      offsets[#offsets + 1] = offsets[#offsets] + #c
    end
    return table.concat(list, "\n") .. "\n", offsets
  end
  local left, l = chars(a)
  local right, r = chars(b)
  local function mark(row, offsets, start, count)
    if count > 0 and offsets[start + count] then
      row.spans = row.spans or {}
      table.insert(row.spans, { offsets[start], offsets[start + count] })
    end
  end
  for _, edit in ipairs((vim.text.diff or vim.diff)(left, right, { result_type = "indices" })) do
    mark(a, l, edit[1], edit[2])
    mark(b, r, edit[3], edit[4])
  end
end

function M.lines(text)
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

local function parse_hunk(h)
  local old, new = h.left.line, h.right.line
  local rows, removed, added = {}, {}, {}
  local function pair()
    for i = 1, math.min(#removed, #added) do
      inline(removed[i], added[i])
    end
    removed, added = {}, {}
  end
  for i = 2, #h.diff do
    local prefix = h.diff[i]:sub(1, 1)
    if prefix == " " or prefix == "+" or prefix == "-" then
      local row = { text = h.diff[i]:sub(2), sign = prefix, target = math.max(1, new) }
      if prefix ~= "+" then
        row.old, old = old, old + 1
      end
      if prefix ~= "-" then
        row.new, new = new, new + 1
      end
      if prefix == "-" then
        table.insert(removed, row)
      elseif prefix == "+" then
        table.insert(added, row)
      else
        pair()
      end
      table.insert(rows, row)
    elseif prefix == "\\" and #rows > 0 then
      rows[#rows].no_newline = true
    end
  end
  pair()
  return rows
end

function M.section(patch, content, ft)
  local section = { hunks = {}, added = 0, removed = 0 }
  -- Arc omits the diff --git header. Supply one so that removed source
  -- lines beginning with "-- " cannot be mistaken for another file.
  local lines = M.lines(patch)
  if lines[1] and lines[1]:match("^%-%-%- ") then
    table.insert(lines, 1, "diff --git a/file b/file")
  end
  local parsed = require("snacks.picker.source.diff").parse(lines)
  local block = parsed.blocks[1]
  if not block or block.unmerged or #block.hunks == 0 then
    section.message = patch ~= "" and vim.trim(patch) or "No text diff for this file"
    return section
  end
  local after = content and M.lines(content)
  local before, start, delta = {}, 1, 0
  for _, h in ipairs(block.hunks) do
    local rows = parse_hunk(h)
    local first = h.right.line + (h.right.count == 0 and 1 or 0)
    local part =
      { rows = rows, first = start, last = first - 1, delta = delta, header = h.diff[1], fallback = h.context }
    table.insert(section.hunks, part)
    -- Reconstruct the old snapshot without another VCS call, including
    -- functions removed in their entirety.
    if after then
      if first > #after + 1 then
        after = nil
      else
        vim.list_extend(before, after, start, first - 1)
      end
    end
    for _, row in ipairs(rows) do
      if after and row.new and row.text ~= after[row.new] then
        after = nil
      end
      if row.old then
        table.insert(before, row.text)
      end
      if row.sign == "+" then
        section.added = section.added + 1
        part.add = part.add or row
      elseif row.sign == "-" then
        section.removed = section.removed + 1
        part.del = part.del or row
      end
    end
    start = first + h.right.count
    delta = delta + h.left.count - h.right.count
  end
  if after then
    vim.list_extend(before, after, start)
    section.lines = after
    if start <= #after then
      table.insert(section.hunks, { first = start, last = #after, delta = delta, tail = true, rows = {} })
    end
  end
  local current = after and functions(content, ft)
  local original
  for _, part in ipairs(section.hunks) do
    if part.add and current then
      part.label, part.decl, part.finish = current(part.add.new, part.add.text)
    end
    if not part.label and part.del and after then
      if original == nil then
        original = functions(table.concat(before, "\n"), ft) or false
      end
      if original then
        part.label, part.decl, part.finish = original(part.del.old, part.del.text)
        part.old_side = part.label ~= nil
      end
    end
    if not part.label and part.fallback then
      part.label = part.fallback
      -- Arc and Git can truncate the context after @@ mid-identifier.
      -- Match its prefix in the unchanged gap before shortening it for display.
      if after then
        for n = part.last, part.first, -1 do
          if vim.startswith(vim.trim(after[n]), part.label) then
            part.decl = n
            break
          end
        end
      end
    end
  end
  return section
end

-- Translate a staged line into the working copy using the unstaged patch.
function M.working_line(section, line)
  local delta = 0
  for _, part in ipairs(section.hunks) do
    if line <= part.last + part.delta then
      return line + delta
    end
    for _, row in ipairs(part.rows) do
      if row.old and row.old >= line then
        return row.old == line and row.target or line + delta
      end
      if not row.old then
        delta = delta + 1
      elseif not row.new then
        delta = delta - 1
      end
    end
  end
  return line + delta
end

return M
