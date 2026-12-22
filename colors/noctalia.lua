-- Тема под Linux: палитру и группы генерирует noctalia shell в lua/matugen.lua и присылает
-- SIGUSR1, когда они сменились (обработчик там же). Обёртка нужна ради g:colors_name: при
-- смене 'background' nvim перечитывает тему с этим именем, а без имени сбрасывает цвета на
-- свои; сам matugen его не ставит.
require("matugen").setup()
vim.g.colors_name = "noctalia"
