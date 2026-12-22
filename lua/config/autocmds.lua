-- Autocmds are automatically loaded on the VeryLazy event
-- Default autocmds that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/autocmds.lua
--
-- Add any additional autocmds here
-- with `vim.api.nvim_create_autocmd`
--
-- Or remove existing autocmds by their group name (which is prefixed with `lazyvim_` for the defaults)
-- e.g. vim.api.nvim_del_augroup_by_name("lazyvim_wrap_spell")
--
-- Страховка от E138 "All main.shada.tmp.X files exist, cannot write ShaDa file".
-- Neovim пишет shada не поверх main.shada, а во временный main.shada.tmp.<a-z>, и
-- оставляет его, если процесс убили до переименования. Когда заняты все 26 букв, каждый
-- выход падает с E138, а история/метки/регистры перестают сохраняться совсем.
-- Подчищаем остатки старше суток: работающий экземпляр столько свой файл не держит.
-- Без автокоманды: запущенный без аргументов nvim LazyVim загружает этот файл на VeryLazy,
-- когда VimEnter уже прошёл.
vim.schedule(function()
  local dir = vim.fn.stdpath("state") .. "/shada"
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("^main%.shada%.tmp%.%a$") then
      local path = dir .. "/" .. name
      local stat = vim.uv.fs_stat(path)
      if stat and os.time() - stat.mtime.sec > 24 * 60 * 60 then
        vim.uv.fs_unlink(path)
      end
    end
  end
end)

-- LazyVim включает wrap всем текстовым файлам (группа lazyvim_wrap_spell), а .txt здесь —
-- в основном выгрузки :SqlExport: с переносом строк колонки широкой таблицы рассыпаются.
-- Группу не удаляем: markdown и сообщениям коммитов перенос нужен. Этот файл грузится после
-- автокоманд LazyVim, поэтому последнее слово за нами.
vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("text_nowrap", { clear = true }),
  pattern = "text",
  desc = "Не переносить длинные строки в .txt",
  callback = function()
    vim.opt_local.wrap = false
  end,
})

-- Репозитории-зеркала T-SQL (c:/repo/dgsql, c:/repo/esql): .sql файлы там в utf-8 с BOM
-- и CRLF.
-- Раньше это задавал .editorconfig внутри dgsql, но Neovim ругался на charset, которого нет
-- в спецификации editorconfig. Из тех настроек здесь остались только те, которых нет в
-- дефолтах: CRLF для новых файлов даёт виндовый fileformats=dos,unix, финальный перевод
-- строки — fixeol, а BOM и обрезку хвостовых пробелов (только в изменённых строках, см.
-- sqlkit.trim) задаём сами. Только *.sql: разметка и json в .claude/ — utf-8 без BOM, и
-- хвостовые пробелы в markdown значимы (перенос строки).
local sql_mirrors = { "/repo/dgsql/", "/repo/esql/" }

local function in_sql_mirror(buf)
  local path = vim.fs.normalize(vim.api.nvim_buf_get_name(buf)):lower()
  for _, root in ipairs(sql_mirrors) do
    if path:find(root, 1, true) then
      return true
    end
  end
  return false
end

local sql_mirror = vim.api.nvim_create_augroup("sql_mirror_repos", { clear = true })

vim.api.nvim_create_autocmd("BufNewFile", {
  group = sql_mirror,
  pattern = "*.sql",
  desc = "Новые .sql в зеркалах T-SQL создавать в utf-8 с BOM + CRLF",
  callback = function(ev)
    if in_sql_mirror(ev.buf) then
      vim.bo[ev.buf].fileencoding = "utf-8"
      vim.bo[ev.buf].bomb = true
      vim.bo[ev.buf].fileformat = "dos"
    end
  end,
})

-- BufNewFile не зовут :saveas, :w имя из безымянного буфера и проводник Snacks (он создаёт
-- файл в 0 байт, и тот открывается через BufReadPost), поэтому новый файл узнаём ещё и при
-- записи. Смотрим на имя буфера, а не на ev.match: при «:w другой.sql» опции остались бы
-- на исходном буфере, и старый файл в cp1251 перекодировался бы следующей записью.
-- Пустой файл не метим при чтении: bomb сразу сделал бы буфер modified.
local function mark_new_file(buf)
  if not vim.bo[buf].modifiable then
    return
  end
  -- у буфера, только что сменившего имя, на диске чужой файл: его кодировка не в счёт
  if not vim.b[buf].sql_renamed then
    local stat, err = vim.uv.fs_stat(vim.api.nvim_buf_get_name(buf))
    -- не «нет файла», а, например, отвалившийся диск — ничего не меняем
    if (stat and stat.size > 0) or (not stat and not (err or ""):find("^ENOENT")) then
      return
    end
  end
  -- у файла со смешанными концами строк \r остался в тексте, и dos дописал бы второй
  if vim.bo[buf].fileformat == "unix" then
    for l, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      local tail = line:match("\r+$")
      if tail then
        vim.api.nvim_buf_set_text(buf, l - 1, #line - #tail, l - 1, #line, {})
      end
    end
  end
  vim.bo[buf].fileencoding = "utf-8"
  vim.bo[buf].bomb = true
  vim.bo[buf].fileformat = "dos"
end

-- :saveas поверх существующего файла: без пометки он получил бы кодировку буфера и мог
-- потерять BOM и CRLF. Метим только при записи — после :file имя буфер стал бы modified
-- сам по себе. Событие приходит и на незагруженный буфер со старым именем: его метка
-- перекодировала бы старый файл. BufNew — для «:w! имя» из безымянного буфера: имя там
-- меняется без BufFilePost, а у обычного нового буфера в этот момент ещё ничего не загружено.
vim.api.nvim_create_autocmd({ "BufFilePost", "BufNew" }, {
  group = sql_mirror,
  pattern = "*.sql",
  desc = "Запомнить, что у буфера сменилось имя: при записи метить как новый файл",
  callback = function(ev)
    if vim.api.nvim_buf_is_loaded(ev.buf) then
      vim.b[ev.buf].sql_renamed = true
    end
  end,
})

-- Прочитан с диска — кодировка уже самого файла. Без этого перекодировался бы каждый файл,
-- открытый из grug-far: он сначала даёт имя пустому буферу и только потом делает :edit!
vim.api.nvim_create_autocmd("BufReadPost", {
  group = sql_mirror,
  pattern = "*.sql",
  desc = "Снять пометку о смене имени: буфер прочитан с диска",
  callback = function(ev)
    vim.b[ev.buf].sql_renamed = nil
  end,
})

vim.api.nvim_create_autocmd("BufWritePre", {
  group = sql_mirror,
  pattern = "*.sql",
  desc = "Пометить новый файл (BOM + CRLF) и обрезать хвостовые пробелы в изменённых строках",
  callback = function(ev)
    if in_sql_mirror(ev.buf) then
      mark_new_file(ev.buf)
      vim.b[ev.buf].sql_renamed = nil
      require("sqlkit.trim").buffer(ev.buf)
    end
  end,
})
