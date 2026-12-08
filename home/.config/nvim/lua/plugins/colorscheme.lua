return {
  {
    "ellisonleao/gruvbox.nvim",
    priority = 1000,
    opts = {
      overrides = {
        CodexPrompt = { fg = "#ebdbb2", bg = "#1e1e1e" },
        CodexPromptAccent = { fg = "#fabd2f", bg = "#1e1e1e" },
        CodexPromptTop = { fg = "#1e1e1e", bg = "#3c3836" },
        CodexPromptBottom = { fg = "#3c3836", bg = "#1e1e1e" },
        ReviewRulerThumb = { bg = "#3f3c3a" },
        ReviewRulerAdded = { fg = "#575832" },
        ReviewRulerRemoved = { fg = "#713a32" },
        ReviewDiffFold = { fg = "#ebdbb2", bg = "#44403d", bold = true },
        ReviewDiffFiller = { fg = "#494949", bg = "#282828" },
        ReviewDiffOldLine = { bg = "#4f2a27" },
        ReviewDiffNewLine = { bg = "#3c4132" },
        ReviewDiffRemoved = { bg = "#833a30" },
        ReviewDiffAdded = { bg = "#4f5336" },
        ReviewDiffAddedText = { bg = "#505335" },
      },
    },
    init = function()
      vim.opt.background = "dark"
    end,
  },
  {
    "LazyVim/LazyVim",
    opts = { colorscheme = "gruvbox" },
  },
}
