local api = vim.api

-- Each pair of Braille dots represents one quarter of a scrollbar row.
local bands = { 0x09, 0x12, 0x24, 0xc0 }
local measurements = {}
local function fine_mark(ctx)
  local win = ctx.winid
  local m = measurements[win]
  if not m then
    if not next(measurements) then
      vim.schedule(function()
        measurements = {}
      end)
    end
    m = {
      total = api.nvim_win_text_height(win, {}).all,
      height = api.nvim_win_get_height(win) - (vim.wo[win].winbar == "" and 0 or 1),
      line = 0,
      pos = 0,
    }
    measurements[win] = m
  end
  if m.total <= m.height or m.height <= 1 then
    return ctx.type == "Cursor" and "━" or "┃"
  end
  local mask = 0
  for _, line in ipairs(ctx.lines) do
    if line < m.line then
      m.line, m.pos = 0, 0
    end
    if line > m.line then
      m.pos = m.pos
        + api.nvim_win_text_height(win, {
          start_row = m.line,
          start_vcol = 0,
          end_row = line,
          end_vcol = 0,
        }).all
      m.line = line
    end
    local offset = m.pos * (m.height - 1) / (m.total - 1) - ctx.row
    local band = math.min(4, math.max(1, math.floor(offset * 4) + 1))
    mask = bit.bor(mask, bands[band])
    if mask == 255 then
      break
    end
  end
  return vim.fn.nr2char(0x2800 + mask)
end

local function setup()
  local providers = require("scrollbar.providers")
  local cache = {}

  local function diff_pair(win)
    local tab = api.nvim_win_get_tabpage(win)
    local old, new = require("config.diff_view").pair(win)
    if old then
      return old, new
    end
    -- winlayout lists ordinary splits in display order, including stacked diffs.
    local panes = {}
    local function collect(node)
      if node[1] == "leaf" then
        if vim.wo[node[2]].diff then
          panes[#panes + 1] = node[2]
        end
      else
        for _, child in ipairs(node[2]) do
          collect(child)
        end
      end
    end
    collect(vim.fn.winlayout(api.nvim_tabpage_get_number(tab)))
    if #panes == 2 then
      return panes[1], panes[2]
    end
  end

  local function contents(buf)
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    if #lines == 1 and lines[1] == "" then
      return ""
    end
    return table.concat(lines, "\n") .. "\n"
  end

  local function changes(win)
    if not vim.wo[win].diff then
      return {}
    end
    local left, right = diff_pair(win)
    if not left then
      return {}
    end
    local a, b = api.nvim_win_get_buf(left), api.nvim_win_get_buf(right)
    local tab = api.nvim_win_get_tabpage(win)
    local key = { a, b, api.nvim_buf_get_changedtick(a), api.nvim_buf_get_changedtick(b), vim.o.diffopt }
    local entry = cache[tab]
    if not entry or not vim.deep_equal(entry.key, key) then
      local options = { result_type = "indices" }
      local flags = {
        iwhite = "ignore_whitespace_change",
        iwhiteall = "ignore_whitespace",
        iwhiteeol = "ignore_whitespace_change_at_eol",
        iblank = "ignore_blank_lines",
        ["indent-heuristic"] = "indent_heuristic",
      }
      for _, opt in ipairs(vim.opt.diffopt:get()) do
        if flags[opt] then
          options[flags[opt]] = true
        end
        options.algorithm = opt:match("^algorithm:(.+)") or options.algorithm
        options.linematch = tonumber(opt:match("^linematch:(%d+)")) or options.linematch
      end
      local before, after = contents(a), contents(b)
      if vim.tbl_contains(vim.opt.diffopt:get(), "icase") then
        before, after = vim.fn.tolower(before), vim.fn.tolower(after)
      end
      entry = { key = key, old = {}, new = {} }
      local diff = (vim.text and vim.text.diff) or vim.diff
      for _, h in ipairs(diff(before, after, options)) do
        for line = h[1], h[1] + h[2] - 1 do
          table.insert(entry.old, { line = line - 1, type = "ReviewRemoved" })
        end
        for line = h[3], h[3] + h[4] - 1 do
          table.insert(entry.new, { line = line - 1, type = "ReviewAdded" })
        end
      end
      cache[tab] = entry
    end
    return win == left and entry.old or entry.new
  end

  providers.register({
    name = "review_diff",
    refresh_owner = { window = "manager" },
    refresh_window = changes,
    setup = function(ctx)
      local group = ctx.create_augroup("review")
      local pending = false
      api.nvim_create_autocmd({ "DiffUpdated", "OptionSet" }, {
        group = group,
        callback = function(ev)
          if pending or (ev.event == "OptionSet" and ev.match ~= "diff" and ev.match ~= "diffopt") then
            return
          end
          pending = true
          vim.schedule(function()
            pending = false
            for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
              if api.nvim_win_get_config(win).relative == "" then
                providers.refresh_window(win)
              end
            end
          end)
        end,
      })
      api.nvim_create_autocmd("TabClosed", {
        group = group,
        callback = function()
          for tab in pairs(cache) do
            if not api.nvim_tabpage_is_valid(tab) then
              cache[tab] = nil
            end
          end
        end,
      })
    end,
  })
  -- An unwrapped window can reserve actual gutter cells only on the left.
  local nowrap_placement = { anchor = "NW", gutter = "outer" }
  local diff_marks = {
    GitAdd = false,
    GitChange = false,
    GitDelete = false,
    MiniDiffAdd = false,
    MiniDiffChange = false,
    MiniDiffDelete = false,
  }
  require("scrollbar").setup({
    providers = { gitsigns = true, mini_diff = true, diagnostic = false, marks = false, search = false },
    exclude = {
      when = function(ctx)
        return not vim.wo[ctx.winid].diff and (ctx.buftype ~= "" or ctx.filetype == "snacks_dashboard")
      end,
    },
    marks = {
      Cursor = { text = fine_mark },
      GitAdd = { text = fine_mark },
      GitChange = { text = fine_mark },
      GitDelete = { text = fine_mark },
      MiniDiffAdd = { text = fine_mark },
      MiniDiffChange = { text = fine_mark },
      MiniDiffDelete = { text = fine_mark },
      ReviewAdded = { text = fine_mark, priority = 1, highlight = "ReviewRulerAdded" },
      ReviewRemoved = { text = fine_mark, priority = 1, highlight = "ReviewRulerRemoved" },
    },
    scrollbar = {
      unit = "screenline",
      hide_on_cursor = false,
      mouse = true,
      track = { highlight = "Normal" },
      thumb = { highlight = "ReviewRulerThumb", hide_if_all_visible = false, blend = 0 },
      overlap = { reserve = "virtual_text", show_through = 20, marks = "glyph" },
      layout = { columns = { { "track", "thumb", { types = { "Cursor" } } }, { "track", "thumb", "marks" } } },
      profiles = {
        {
          match = {
            when = function(ctx)
              return vim.wo[ctx.winid].diff and not vim.wo[ctx.winid].wrap
            end,
          },
          placement = nowrap_placement,
          marks = diff_marks,
        },
        { match = {
          when = function(ctx)
            return vim.wo[ctx.winid].diff
          end,
        }, marks = diff_marks },
        { match = {
          when = function(ctx)
            return not vim.wo[ctx.winid].wrap
          end,
        }, placement = nowrap_placement },
      },
    },
  })
end

return {
  "petertriho/nvim-scrollbar",
  commit = "83b7e469ecc8275ab702d4bc5b85c40dab80c2e6",
  lazy = false,
  cond = function()
    return not vim.g.vscode
  end,
  config = setup,
}
