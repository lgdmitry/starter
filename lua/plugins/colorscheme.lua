-- Тема своя на каждой системе: под Windows nvim повторяет окно Herdr (colors/herdr.lua),
-- под Linux цвета задаёт noctalia shell (colors/noctalia.lua). Одна на всех не годится:
-- при старте herdr рисовался поверх палитры noctalia.
local scheme = vim.fn.has("win32") == 1 and "herdr" or "noctalia"

return {
  -- обе темы рисуются через base16-nvim
  { "RRethy/base16-nvim", lazy = false, priority = 1000 },
  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = scheme,
    },
  },
}
