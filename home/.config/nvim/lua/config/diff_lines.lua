local M = {}
local api = vim.api

-- Map a current line back to the original text. For a replacement, the
-- second result is a possible counterpart within the same hunk.
function M.original_line(original, current, row)
  local diff = (vim.text and vim.text.diff) or vim.diff
  local offset = 0
  for _, hunk in ipairs(diff(original, current, { result_type = "indices", algorithm = "histogram" })) do
    local old, removed, start, added = unpack(hunk)
    -- For a deletion, xdiff reports the line immediately before the gap.
    if row < start or (added == 0 and row == start) then
      break
    end
    if row < start + added then
      local index = row - start
      return nil, index < removed and old + index or nil
    end
    offset = offset + removed - added
  end
  return row + offset
end

local function unique_line(lines, text)
  local found
  for i, line in ipairs(lines) do
    if line == text then
      if found then
        return
      end
      found = i
    end
  end
  return found
end

function M.position(from, pos, to)
  if from == to then
    return pos
  end
  local before = api.nvim_buf_get_lines(to, 0, -1, false)
  local after = api.nvim_buf_get_lines(from, 0, -1, false)
  local function contents(lines)
    return table.concat(lines, "\n") .. "\n"
  end
  local row, replacement = M.original_line(contents(before), contents(after), pos[1])
  if row then
    return { row, pos[2] }
  end
  local original = after[pos[1]]
  -- A moved block appears as deletion and insertion. A unique occurrence
  -- still gives the language server the original source line.
  local moved = original:find("%S") and unique_line(before, original)
  if moved and unique_line(after, original) then
    return { moved, pos[2] }
  end
  if replacement then
    local changed = before[replacement]
    local prefix = original:sub(1, pos[2]):match("[%w_]*$")
    local suffix = original:sub(pos[2] + 1):match("^[%w_]+")
    if suffix then
      local pattern = "%f[%w_]" .. prefix .. suffix .. "%f[^%w_]"
      local first, last = changed:find(pattern)
      if first and not changed:find(pattern, last + 1) then
        return { replacement, first - 1 + #prefix }
      end
    end
  end
end

return M
