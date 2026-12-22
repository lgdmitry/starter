-- Тема в цвет окна Herdr: палитры его встроенных тем graphite (тёмная) и paper
-- (светлая), снятые через themes() мода herdr-app 0.1.21. Herdr хранит эти пресеты
-- внутри себя, на диске их нет — поменяется тема в Herdr, палитру переснять.
-- Отрисовка через base16-nvim: он уже стоит (lua/plugins/base16.lua) и знает
-- группы treesitter, LSP и популярных плагинов.
local palettes = {
  dark = { -- graphite
    base00 = "#17191d", -- background
    base01 = "#25272b", -- popover
    base02 = "#394454", -- selection
    base03 = "#818793", -- ansi8: комментарии
    base04 = "#98999b", -- muted
    base05 = "#d2d4d9", -- terminal_foreground
    base06 = "#eeeeef", -- foreground
    base07 = "#f0f0f2", -- ansi15
    base08 = "#dc8c95", -- ansi1
    base09 = "#f0a5ad", -- ansi9
    base0A = "#d8be87", -- ansi3
    base0B = "#a6bd91", -- ansi2
    base0C = "#8cbdc3", -- ansi6
    base0D = "#96b2d7", -- ansi4 = accent
    base0E = "#b5a2ce", -- ansi5
    base0F = "#b0cbef", -- ansi12
  },
  light = { -- paper
    base00 = "#ffffff",
    base01 = "#f1f1ee", -- chrome
    base02 = "#cfdcf5",
    base03 = "#7b7e87",
    base04 = "#69696b",
    base05 = "#25272c",
    base06 = "#1b1b1e",
    base07 = "#111214",
    base08 = "#c62a2a",
    base09 = "#d1242f",
    base0A = "#8f5d00",
    base0B = "#1a7f37",
    base0C = "#0f6f74",
    base0D = "#1f62d0",
    base0E = "#7a45c8",
    base0F = "#0969da",
  },
}

require("base16-colorscheme").setup(palettes[vim.o.background] or palettes.dark)
vim.g.colors_name = "herdr"

-- Herdr сменил светлую/тёмную тему — терминал сообщает новый фон, nvim меняет
-- 'background'; перерисовываемся, пока выбрана именно эта тема.
vim.api.nvim_create_autocmd("OptionSet", {
  group = vim.api.nvim_create_augroup("herdr_colors", { clear = true }),
  pattern = "background",
  callback = function()
    if vim.g.colors_name == "herdr" then
      vim.cmd.colorscheme("herdr")
    end
  end,
})
