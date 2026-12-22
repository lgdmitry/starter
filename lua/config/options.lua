-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here
--
-- ucs-bom первым: без него UTF-16 читается как cp1251, мусором
vim.opt.fileencodings = "ucs-bom,utf-8,cp1251"
vim.g.lazyvim_rust_diagnostics = "rust-analyzer"

-- Провайдеры не используются (плагинов на python/perl/ruby/node нет), а checkhealth
-- на каждый ругается; для Python 3.14 без модуля neovim проверка ещё и падает.
vim.g.loaded_node_provider = 0
vim.g.loaded_perl_provider = 0
vim.g.loaded_python3_provider = 0
vim.g.loaded_ruby_provider = 0
vim.g.snacks_animate = false

-- ftplugin/sql.vim из runtime вешает в insert-режиме <C-Left>/<C-Right> на
-- sqlcomplete#DrillOutOfColumns()/DrillIntoTable(), но extras/lang/sql.lua из
-- LazyVim выставляет g:loaded_sql_completion, из-за чего autoload/sqlcomplete.vim
-- завершается до объявления функций -> E117 при движении курсора по словам.
vim.g.omni_sql_no_default_maps = 1

-- Diff (gitsigns diffthis, diffview) показывает файл целиком: по умолчанию неизменённое
-- сворачивается до 6 строк контекста, а при ревью процедуры нужно видеть её всю.
-- Через огромный context, а не foldenable=false: diffview сам включает foldenable в
-- своих окнах, а у :diffthis из gitsigns нет события, на которое можно повеситься.
vim.opt.diffopt:append("context:99999")

-- В esql много легаси-файлов с расширением .SQL, а vim.filetype сверяет расширение
-- с учётом регистра (fileignorecase на это не влияет) — filetype оставался пустым,
-- и весь SQL-слой (K, :SqlLint, :SqlFormat, отступы) на них не включался.
vim.filetype.add({ extension = { SQL = "sql" } })

-- Английская раскладка Windows во всех режимах, кроме insert (см. config/keyboard.lua).
-- Здесь, а не в config/autocmds.lua: тот грузится на VeryLazy, то есть уже после
-- VimEnter, и первого сброса раскладки на старте не случилось бы вовсе.
require("config.keyboard").setup()

-- Шрифт, анимации и клавиши GUI-клиента; вне Neovide ничего не делает.
require("config.neovide").setup()

-- .sql подсвечивает синтаксис Vim, а не treesitter (почему — lua/plugins/treesitter.lua).
-- По умолчанию он берёт диалект Oracle, где нет GO, RAISERROR, EXEC, ISNULL и PRINT.
-- SQL Anywhere — это Sybase, родня T-SQL: из штатных диалектов ближе всех.
vim.g.sql_type_default = "sqlanywhere"
