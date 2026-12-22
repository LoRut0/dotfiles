-- Convert between a wrapped view in Neovim and its absolute display row.
local M = {}
local api, fn = vim.api, vim.fn
local bounded_height = fn.has("nvim-0.12") == 1

-- nvim_win_get_height includes a winbar. getwininfo reports text rows.
function M.height(win)
  return fn.getwininfo(win)[1].height
end

function M.view_top(win, top, view)
  local skipped = 0
  if view.skipcol > 0 then
    skipped = api.nvim_win_text_height(win, {
      start_row = view.topline - 1,
      start_vcol = 0,
      end_row = view.topline - 1,
      end_vcol = view.skipcol,
    }).all
  end
  return top - view.topfill + skipped
end

function M.skip_columns(line, rows)
  if rows <= 0 then
    return 0
  end
  local opts = { start_row = line - 1, start_vcol = 0, end_row = line - 1 }
  if bounded_height then
    opts.max_height = rows
    return api.nvim_win_text_height(0, opts).end_vcol
  end
  -- On 0.11 text_height accepts end_vcol but cannot stop at a screen row.
  local lo, hi = 0, fn.virtcol({ line, "$" })
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    opts.end_vcol = mid
    if api.nvim_win_text_height(0, opts).all <= rows then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return lo
end

-- Keep the cursor near the viewport center even when a single line
-- occupies more than one screen. Neovim requires a byte column here.
function M.cursor(line, rows)
  local skip = M.skip_columns(line, rows)
  local col = skip > 0 and math.max(0, fn.virtcol2col(0, line, skip + 1) - 1) or 0
  return { lnum = line, col = col }
end

return M
