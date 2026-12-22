local function setup()
  local review = require("config.scrollbar.review")
  review.register()
  -- An unwrapped window can reserve actual gutter cells only on the left.
  local nowrap_placement = { anchor = "NW", gutter = "outer" }
  -- Neovim can restore 'diff' when a reviewed file is opened in an ordinary tab.
  local function has_diff_pair(ctx)
    return review.pair(ctx.winid) ~= nil
  end
  local diff_marks = {
    ReviewAdded = {},
    ReviewRemoved = {},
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
      Cursor = { text = "━" },
      MiniDiffAdd = { text = "┃" },
      MiniDiffChange = { text = "┃" },
      MiniDiffDelete = { text = "┃" },
      GitDelete = { text = "┃" },
      ReviewAdded = { text = "┃", priority = 1, highlight = "ReviewRulerAdded" },
      ReviewRemoved = { text = "┃", priority = 1, highlight = "ReviewRulerRemoved" },
    },
    scrollbar = {
      unit = "screenline",
      marks = { ReviewAdded = false, ReviewRemoved = false },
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
              return not vim.wo[ctx.winid].wrap and has_diff_pair(ctx)
            end,
          },
          placement = nowrap_placement,
          marks = diff_marks,
        },
        { match = { when = has_diff_pair }, marks = diff_marks },
        {
          match = {
            when = function(ctx)
              return not vim.wo[ctx.winid].wrap
            end,
          },
          placement = nowrap_placement,
        },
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
