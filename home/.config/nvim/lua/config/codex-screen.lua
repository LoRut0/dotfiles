-- Track cursor and cell styles; Neovim remains the terminal renderer.
-- Codex's synchronized repaint ends with its composer cursor. The contiguous
-- painted band containing it gives the input bounds without reading footer text.
local Screen = {}
Screen.__index = Screen
-- Codex leaves two columns for its prompt glyph and separator.
local input_col = 3

function Screen.new(width, height, on_status, on_frame)
  local self = setmetatable({ pending = "", bg = false, visible = false }, Screen)
  self.on_status, self.on_frame = on_status, on_frame
  self:resize(width, height)
  return self
end

function Screen:resize(width, height)
  if self.width == width and self.height == height then
    return
  end
  self.width, self.height = width, height
  self.cells, self.frame = {}, nil
  self.x, self.y, self.top, self.bottom = 1, 1, 1, height
end

function Screen:paint(row, first, last, printed)
  self.cells[row] = self.cells[row] or {}
  if first <= input_col and last >= input_col then
    self.cells[row].dim_input = printed and self.dim or nil
  end
  for col = math.max(1, first), math.min(self.width, last) do
    self.cells[row][col] = self.bg
  end
end

function Screen:scroll(count)
  for _ = 1, math.min(math.abs(count), self.bottom - self.top + 1) do
    if count > 0 then
      for row = self.top, self.bottom - 1 do
        self.cells[row] = self.cells[row + 1]
      end
      self.cells[self.bottom] = {}
      self:paint(self.bottom, 1, self.width)
    else
      for row = self.bottom, self.top + 1, -1 do
        self.cells[row] = self.cells[row - 1]
      end
      self.cells[self.top] = {}
      self:paint(self.top, 1, self.width)
    end
  end
end

function Screen:linefeed()
  if self.y == self.bottom then
    self:scroll(1)
  else
    self.y = math.min(self.height, self.y + 1)
  end
end

function Screen:band()
  local color = (self.cells[self.y] or {})[math.min(self.x, self.width)]
  if not self.visible or not color then
    return
  end
  local function matches(row)
    local cells = self.cells[row] or {}
    for col = 1, self.width do
      if cells[col] ~= color then
        return false
      end
    end
    return true
  end
  if not matches(self.y) then
    return
  end
  local first, last = self.y, self.y
  while first > 1 and matches(first - 1) do
    first = first - 1
  end
  while last < self.height and matches(last + 1) do
    last = last + 1
  end
  local band = { first = first, last = last, width = self.width, height = self.height }
  -- The empty composer draws dim placeholder text under its cursor. Going
  -- home in a nonempty command moves the cursor there without the dim style.
  if last == first + 2 and self.y == first + 1 and self.x == input_col and self.cells[self.y].dim_input then
    band.empty = true
  end
  return band
end

function Screen:sgr(params)
  local i = 1
  while i <= #params do
    local p = params[i]
    if p == 0 then
      self.bg, self.dim = false, nil
    elseif p == 2 then
      self.dim = true
    elseif p == 22 then
      self.dim = nil
    elseif p == 49 then
      self.bg = false
    elseif (p >= 40 and p <= 47) or (p >= 100 and p <= 107) then
      self.bg = tostring(p)
    elseif p == 38 or p == 48 then
      local size = params[i + 1] == 2 and 4 or 2
      if p == 48 then
        self.bg = table.concat(params, ";", i + 1, math.min(#params, i + size))
      end
      i = i + size
    end
    i = i + 1
  end
end

-- Redraws repeat the same colors, cursor positions and private modes. Cache
-- their read-only parameters, with a bound on both entry count and body size.
local param_cache, cache_size = {}, 0

local function parameters(body, private)
  local cached = param_cache[body]
  if cached then
    return cached
  end
  local params = {}
  local start = private and 2 or 1
  while true do
    local sep = body:find(";", start, true)
    params[#params + 1] = tonumber(body:sub(start, sep and sep - 1)) or 0
    if not sep then
      break
    end
    start = sep + 1
  end
  if #body <= 48 then
    if cache_size == 128 then
      param_cache, cache_size = {}, 0
    end
    param_cache[body] = params
    cache_size = cache_size + 1
  end
  return params
end

function Screen:csi(body, cmd)
  local private = body:sub(1, 1) == "?"
  local p = parameters(body, private)
  local n = p[1] == 0 and 1 or p[1]
  if private then
    for _, mode in ipairs(p) do
      if mode == 25 then
        self.visible = cmd == "h"
      elseif mode == 2026 then
        local completed = self.sync and cmd == "l"
        self.sync = cmd == "h"
        if completed then
          self.frame = self:band()
          if self.on_frame then
            self.on_frame(self.frame)
          end
        end
      end
    end
  elseif cmd == "H" or cmd == "f" then
    self.y, self.x = math.min(self.height, n), math.min(self.width, math.max(1, p[2] or 1))
  elseif cmd == "A" then
    self.y = math.max(1, self.y - n)
  elseif cmd == "B" or cmd == "e" then
    self.y = math.min(self.height, self.y + n)
  elseif cmd == "C" or cmd == "a" then
    self.x = math.min(self.width, self.x + n)
  elseif cmd == "D" then
    self.x = math.max(1, self.x - n)
  elseif cmd == "G" or cmd == "`" then
    self.x = math.min(self.width, n)
  elseif cmd == "d" then
    self.y = math.min(self.height, n)
  elseif cmd == "m" then
    self:sgr(p)
  elseif cmd == "K" then
    self:paint(self.y, p[1] == 0 and self.x or 1, p[1] == 1 and self.x or self.width)
  elseif cmd == "J" and p[1] ~= 3 then
    local first, last = p[1] == 0 and self.y or 1, p[1] == 1 and self.y or self.height
    for row = first, last do
      self:paint(row, row == self.y and p[1] == 0 and self.x or 1, row == self.y and p[1] == 1 and self.x or self.width)
    end
  elseif cmd == "X" then
    self:paint(self.y, self.x, self.x + n - 1)
  elseif cmd == "r" then
    self.top, self.bottom = n, math.max(n, p[2] or self.height)
    self.x, self.y = 1, 1
  elseif cmd == "S" or cmd == "T" then
    self:scroll(cmd == "S" and n or -n)
  elseif cmd == "s" then
    self.saved = { self.x, self.y }
  elseif cmd == "u" and self.saved then
    self.x, self.y = unpack(self.saved)
  end
end

function Screen:status(payload)
  if payload == "state=clear" then
    self.on_status("clear")
    return
  end
  local fields = {}
  for key, value in payload:gmatch("([%w_]+)=([^:]+)") do
    fields[key] = value
  end
  if fields.app == "codex" then
    self.on_status(fields.state, fields.kind)
  end
end

local function string_end(text, start, osc)
  if not osc then
    return text:find("\27\\", start, true)
  end
  -- OSC ends at BEL or ST. Searching independently for both rescans the
  -- remainder of a link-heavy repaint for every absent BEL.
  local pos = text:find("[\7\27]", start)
  while pos do
    if text:byte(pos) == 7 then
      return pos, pos
    elseif text:sub(pos + 1, pos + 1) == "\\" then
      return pos, pos + 1
    end
    pos = text:find("[\7\27]", pos + 1)
  end
end

-- Printable ASCII occupies one cell per byte. Paint each contiguous row
-- in one pass, wrapping only when the next character would exceed it.
function Screen:ascii(count)
  while count > 0 do
    if self.x > self.width then
      self.x = 1
      self:linefeed()
    end
    local take = math.min(count, math.max(1, self.width - self.x + 1))
    self:paint(self.y, self.x, self.x + take - 1, true)
    self.x = self.x + take
    count = count - take
  end
end

function Screen:feed(data)
  local text = self.pending .. data
  local widths
  local i = 1
  while i <= #text do
    local b = text:byte(i)
    if b == 27 then
      local kind = text:sub(i + 1, i + 1)
      if kind == "" then
        break
      elseif kind == "[" then
        local finish = text:find("[\64-\126]", i + 2)
        if not finish then
          break
        end
        self:csi(text:sub(i + 2, finish - 1), text:sub(finish, finish))
        i = finish + 1
      elseif kind == "]" or kind == "P" or kind == "_" or kind == "^" then
        local a, z = string_end(text, i + 2, kind == "]")
        if not a then
          break
        end
        if kind == "]" and self.on_status and text:sub(i + 2, i + 6) == "7501;" then
          self:status(text:sub(i + 7, a - 1))
        end
        i = z + 1
      else
        if kind == "M" then
          if self.y == self.top then
            self:scroll(-1)
          else
            self.y = math.max(1, self.y - 1)
          end
        elseif kind == "D" or kind == "E" then
          self:linefeed()
          if kind == "E" then
            self.x = 1
          end
        elseif kind == "7" then
          self.saved = { self.x, self.y }
        elseif kind == "8" and self.saved then
          self.x, self.y = unpack(self.saved)
        end
        i = i + 2
      end
    elseif b < 32 or b == 127 then
      if b == 13 then
        self.x = 1
      elseif b == 10 then
        self:linefeed()
      elseif b == 8 then
        self.x = math.max(1, self.x - 1)
      elseif b == 9 then
        self.x = math.min(self.width, self.x + 8 - (self.x - 1) % 8)
      end
      i = i + 1
    elseif b < 127 then
      local finish = text:find("[^ -~]", i + 1) or #text + 1
      self:ascii(finish - i)
      i = finish
    else
      local size = b < 224 and 2 or b < 240 and 3 or 4
      if i + size - 1 > #text then
        break
      end
      -- Widths depend on Neovim's display settings. Reuse them only within
      -- this PTY chunk, including for repeated multibyte transcript text.
      widths = widths or {}
      local char = text:sub(i, i + size - 1)
      local width = widths[char]
      if not width then
        width = vim.fn.strdisplaywidth(char)
        widths[char] = width
      end
      if self.x + width - 1 > self.width then
        self.x = 1
        self:linefeed()
      end
      self:paint(self.y, self.x, self.x + width - 1, true)
      self.x = self.x + width
      i = i + size
    end
  end
  self.pending = text:sub(i)
end

return Screen
