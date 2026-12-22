return {
  -- По умолчанию — herdr (colors/herdr.lua): палитры тем Herdr graphite / paper
  -- через base16-nvim, тёмная или светлая по 'background'. Плагины ниже остаются
  -- для :colorscheme gruvbox / kanagawa / graphite-purple на пробу.
  { "RRethy/base16-nvim", lazy = false, priority = 1000 },
  {
    "LazyVim/LazyVim",
    opts = {
      colorscheme = "herdr",
    },
  },
}
