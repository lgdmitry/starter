-- nvim, которого запускает herdr-nvim (alt-e в Herdr): он стартует без файла, и
-- LazyVim показывал бы дашборд, хотя файлы открывают из дерева herdr-nvim справа.
-- Свой session.lua там тоже молчит: nvim стартует --headless (интерфейс
-- подключается позже через --remote-ui), а на VimEnter без интерфейса сессия не
-- грузится. HERDR_WORKSPACE_ID ставит только herdr-nvim; nvim, запущенный руками в
-- терминале Herdr, работает как обычно.
local v = vim.env.HERDR_WORKSPACE_ID
if v == nil or v == "" then
  return {}
end

return {
  { "folke/snacks.nvim", opts = { dashboard = { enabled = false } } },
}
