-- :SqlQueryFile / :SqlConn — файл запроса рядом с процедурой и его подключение.
-- Выполнение (:SqlRun) — в mssql.sections, выгрузка — в mssql.export.
--
-- Запрос — постоянный (b:sqlquery = "file"): файл в .claude/scratchpad/sqlquery текущего
-- репозитория, а без неё — в M.dir (см. home_dir); он переживает перезапуск и сессии. Подключение записано в нём первой строкой (`-- sqlquery: conn/db`) — b:sqlctx
-- в файле не сохранишь, а строку видно, её можно поправить руками (после :w она
-- перечитывается), и файл при копировании уносит её с собой. Имя файла — `conn@db.sql`
-- (`~N` при совпадении), :SqlConn переименовывает файл вслед за подключением, q
-- добавляет метку из запроса (`conn@db~orders.sql`), а пустой — стирает.
-- К подключению запрос привязан через b:sqlctx, как и окна ответа, поэтому новый,
-- заведённый из него, берёт подключение текущего, а не правила.
--
-- Клавиши глобальные (группа <leader>d, см. plugins/which-key.lua):
--   <leader>dt   — завести новый запрос для подключения/базы текущего файла
--                  (в самом запросе — к его паре); занятое имя — ~2, ~3…
--   <leader>dT   — то же, но подключение и база спрашиваются
--   (не <leader>dp: у LazyVim это группа profiler — <leader>dpp, <leader>dph, <leader>dps)
--   <leader>ds   — в обычном .sql: записать ему цель первой строкой `-- sqlquery: conn/db`,
--                  после чего <leader>dd и остальные идут туда без вопросов
--   <F5>         — в буфере запроса то же, что <leader>dx, но и в режиме вставки (в
--                  остальных <F5> выкладывает файл, см. mssql.deploy)
-- В самом буфере запроса <leader>dx работает и в обычном режиме — на весь буфер,
-- <leader>ds (:SqlConn) меняет его подключение и базу, а q сохраняет и закрывает его
-- (ценой записи макросов: в запросе она нужна реже, чем закрыть его тем же движением,
-- что и ответ). С ! (:SqlQueryFile!) спрашиваются подключение и база.

local sql = require("mssql.conn")
local target = require("mssql.target")
local sqlwin = require("mssql.win")
local sections = require("mssql.sections")

local M = {}

---Общая папка постоянных запросов — для всего, что не в репозитории со своей (REPO_DIR).
M.dir = vim.fs.normalize(vim.fn.stdpath("data")) .. "/sqlquery"

---Папка для разового в репозитории: она уже есть и уже в .gitignore, и запрос там видит
---Claude, работающий в этом репозитории. Сами её не создаём: нет её — нет и .gitignore, и
---запросы попали бы в git status.
local SCRATCHPAD = "/.claude/scratchpad"
---Запросы — в своей подпапке: чистка (M.prune) не должна видеть чужие файлы рядом.
local REPO_DIR = SCRATCHPAD .. "/sqlquery"

---Где persistence.nvim держит сессии (его умолчание): запрос, открытый в сессии другого
---проекта, чистка тоже считает открытым.
M.session_dir = vim.fs.normalize(vim.fn.stdpath("state")) .. "/sessions"

local notify = sql.notifier("SqlQuery")

local HEADER = target.HEADER

---Папка запросов репозитория, где лежит path; nil — не репозиторий или без scratchpad.
---@return string?
local function repo_dir(path)
  local root = vim.fs.root(path, ".git")
  root = root and vim.fs.normalize(root)
  if root and vim.fn.isdirectory(root .. SCRATCHPAD) == 1 then
    return root .. REPO_DIR
  end
end

---Куда заводить запрос из текущего буфера: в репозиторий его файла, а нет файла (пустой
---буфер, окно ответа, проводник) — в репозиторий рабочей папки. Файл вне репозитория —
---в общую: рабочая папка о нём ничего не говорит.
local function home_dir()
  local file = (vim.b.sqlctx or {}).file or ""
  if file == "" and vim.bo.buftype == "" then
    file = vim.api.nvim_buf_get_name(0)
  end
  return repo_dir(file ~= "" and file or vim.uv.cwd()) or M.dir
end

---Папки, где ищут и чистят запросы: своя для буфера, рабочей папки и общая. Другие
---репозитории не смотрим: их список неоткуда взять, а их запросы здесь не нужны.
---@return string[]
local function dirs()
  local out, seen = {}, {}
  for _, dir in ipairs({ home_dir(), repo_dir(vim.uv.cwd()) or M.dir, M.dir }) do
    if not seen[dir:lower()] then
      seen[dir:lower()] = true
      out[#out + 1] = dir
    end
  end
  return out
end

---Файлы запросов всех dirs().
---@return string[]
local function query_files()
  local out = {}
  for _, dir in ipairs(dirs()) do
    -- не glob(): скобки в пути репозитория он понял бы как шаблон
    for name, kind in vim.fs.dir(dir) do
      if kind == "file" and name:lower():match("%.sql$") then
        out[#out + 1] = dir .. "/" .. name
      end
    end
  end
  return out
end

---Постоянный ли это запрос — по пути, а не по b:sqlquery: вызывается из BufReadPost,
---когда переменных у буфера ещё нет. Репозиторий — любой, не только текущий: запрос
---соседнего мог прийти из сессии.
function M.is_query_file(path)
  path = vim.fs.normalize(path):lower()
  local dir = M.dir:lower() .. "/"
  return path:match("%.sql$") ~= nil and (path:sub(1, #dir) == dir or path:find(REPO_DIR .. "/", 1, true) ~= nil)
end

---Часть до `@` в имени, похожем на автоматическое (`conn@db`, `conn@db~…`); nil — не похоже.
---@return string?
local function auto_prefix(name)
  return name:match("^([^@]+)@[^@~]+$") or name:match("^([^@]+)@[^@~]+~[^@]+$")
end

---Имя файла, заведённого самим <leader>dt: `conn@db`, с `~N` при совпадении, а после q —
---`conn@db~метка` (см. M.slug). Только такие :SqlConn и q переименовывают, а prune
---стирает — названные руками (:SqlQueryFile имя) остаются как есть. Одной `@` для этого
---мало: `otchet@buh` назвали руками, поэтому перед ней должно стоять подключение.
---@param list table[]? подключения, если уже прочитаны
local function is_auto(name, list)
  local prefix = auto_prefix(name)
  return prefix ~= nil and sql.by_name(list or sql.connections(""), prefix) ~= nil
end

---Метка из имени автоматического файла: `conn@db~orders~2` → orders, у `conn@db~2` — нет.
local function slug_of(name)
  local tail = name:match("^[^@]+@[^@~]+~(.+)$")
  tail = tail and tail:gsub("~%d+$", "")
  if tail and not tail:match("^%d+$") then
    return tail
  end
end

---Строка, пригодная в имя файла: без запрещённых в Windows знаков и без ~/@ (ими
---размечено само имя), не длиннее 40 символов.
local function clean(s)
  s = vim.fn.strcharpart(vim.trim((s:gsub('[/\\:*?"<>|~@%s]+', "_"))), 0, 40)
  s = s:gsub("^_+", ""):gsub("_+$", "")
  return s ~= "" and s or nil
end

---Метка запроса для имени файла: по ней запрос узнают в :SqlQueryFile <Tab> среди
---десятка `conn@db~N`. Первая строка после заголовка, если это комментарий, — его
---писали как раз как подпись; иначе первый объект после from/join/exec/update/into
---(без схемы, скобок, табличных переменных и #временных таблиц).
---@return string?
function M.slug(lines)
  local body = {}
  for i, line in ipairs(lines) do
    if not (i == 1 and sections.parse_header(line)) then
      body[#body + 1] = line
    end
  end
  for _, line in ipairs(body) do
    if vim.trim(line) ~= "" then
      local comment = line:match("^%s*%-%-+%s*(.-)%s*$")
      if comment and comment ~= "" then
        return clean(comment)
      end
      break
    end
  end
  local text = table.concat(body, "\n"):gsub("/%*.-%*/", " "):gsub("%-%-[^\n]*", " "):gsub("'[^']*'", " ")
  local keywords = { from = true, join = true, exec = true, execute = true, update = true, into = true }
  for pos, word in text:gmatch("()([%a_]+)") do
    if keywords[word:lower()] then
      local ident = text:match('^%s+([%w_%.%[%]"#@]+)', pos + #word)
      local name = ident and ident:gsub('[%[%]"]', ""):match("([^%.]+)$")
      if name and not name:match("^[#@]") then
        return clean(name)
      end
    end
  end
end

---Пустой ли постоянный запрос: кроме строки подключения — ничего.
function M.is_empty(lines)
  for i, line in ipairs(lines) do
    if vim.trim(line) ~= "" and not (i == 1 and sections.parse_header(line)) then
      return false
    end
  end
  return true
end

---Путь постоянного запроса к паре в папке dir. self — сам переименовываемый файл: его имя
---не занято. slug — метка после `~`.
local function auto_path(dir, conn, database, self, slug)
  local base = ("%s/%s@%s"):format(dir, conn, database) .. (slug and "~" .. slug or "")
  local path, n = base .. ".sql", 1
  -- диск регистронезависимый: dgsql_dev@Crocus и dgsql_dev@crocus — один файл
  while vim.uv.fs_stat(path) and path:lower() ~= (self or ""):lower() do
    n = n + 1
    path = ("%s~%d.sql"):format(base, n)
  end
  return path
end

---Имена постоянных запросов (без .sql) — для дополнения и списка. Одно имя в двух папках
---— один раз: откроется всё равно первый (см. M.open_file).
function M.names(arglead)
  local out, seen = {}, {}
  for _, path in ipairs(query_files()) do
    local name = vim.fn.fnamemodify(path, ":t:r")
    if not seen[name:lower()] and name:lower():find((arglead or ""):lower(), 1, true) == 1 then
      seen[name:lower()] = true
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

---Имена файлов (без пути, в нижнем регистре), открытых не в этом nvim: в сохранённых
---сессиях — там они строками `badd` — и в других запущенных nvim — у открытого там файла
---есть swap.
---@return table<string, boolean>
local function open_elsewhere()
  local names = {}
  local function add(path)
    names[vim.fn.tolower(vim.fs.basename(vim.fs.normalize(path)))] = true
  end
  for _, session in ipairs(vim.fn.glob(M.session_dir .. "/*.vim", true, true)) do
    for _, line in ipairs(vim.fn.readfile(session)) do
      local path = line:match("^badd %+%d+ (.-)\r?$")
      if path then
        -- :mksession экранирует пробелы, # и % обратным слешем; разделители у него прямые
        add((path:gsub("\\(.)", "%1")))
      end
    end
  end
  -- имя swap — полный путь файла с % вместо разделителей. Отбираем по имени: swapinfo
  -- читает файл, а чужих swap накапливаются сотни. Папка в репозиториях зовётся так же
  local ours = "%" .. vim.fn.tolower(vim.fs.basename(M.dir)) .. "%"
  for _, swap in ipairs(vim.fn.swapfilelist()) do
    if vim.fn.tolower(vim.fs.basename(swap)):find(ours, 1, true) then
      local info = vim.fn.swapinfo(swap)
      -- pid = 0 — процесса уже нет. Такие swap остаются после каждого падения, и считай
      -- мы их открытыми, их запросы не стёрлись бы никогда
      if info.fname and info.pid ~= 0 then
        add(info.fname)
      end
    end
  end
  return names
end

---Стереть автоматические запросы (`conn@db`, `conn@db~N`), не менявшиеся с прошлых
---суток. <leader>dt заводит новый файл на каждый запрос, и они копились сотнями, хотя
---нужны только сегодня. Файлом, а не временным буфером, они остаются ради того, чтобы
---случайно закрытый запрос можно было открыть снова (:SqlQueryFile <Tab>), — на
---следующий день это уже не нужно. Названные руками (:SqlQueryFile имя) живут, пока
---их не удалят: имя им давали, чтобы сохранить. Граница — начало сегодняшнего дня, а не
---24 часа: вчерашний вечерний запрос утром так же не нужен. Открытые не трогаем — ни
---здесь (листнутый незагруженный тоже открыт: сессия добавляет файлы через badd), ни в
---сессиях других проектов, ни в других запущенных nvim (open_elsewhere).
---@param now? integer для тестов
function M.prune(now)
  local today = os.date("*t", now)
  local since = os.time({ year = today.year, month = today.month, day = today.day, hour = 0 })
  -- сессии, swap и подключения (загрузка dadbod, поиск .env) читаем только ради
  -- кандидата и один раз: prune идёт на старте nvim
  local elsewhere, list
  for _, path in ipairs(query_files()) do
    local stat = vim.uv.fs_stat(path)
    local name = vim.fn.fnamemodify(path, ":t:r")
    -- сначала дешёвое: поиск буфера — перебор всех открытых, а файлов в каталоге сотни
    if stat and stat.mtime.sec < since and auto_prefix(name) then
      local buf = sql.find_buf(path)
      if not (buf and (vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buflisted)) then
        elsewhere = elsewhere or open_elsewhere()
        if not elsewhere[vim.fn.tolower(vim.fs.basename(path))] then
          list = list or sql.connections("")
          if is_auto(name, list) then
            os.remove(path)
          end
        end
      end
    end
  end
end

---prune после старта: сессия восстанавливается на VimEnter (lua/config/session.lua), и
---до этого открытые вчера запросы ещё не в буферах — стёрлись бы из-под неё.
---vim.schedule — чтобы пропустить вперёд все обработчики VimEnter.
local function prune_after_startup()
  local function later()
    vim.schedule(function()
      M.prune()
    end)
  end
  if vim.v.vim_did_enter == 1 then
    return later()
  end
  vim.api.nvim_create_autocmd("VimEnter", {
    group = vim.api.nvim_create_augroup("sqlquery_prune", { clear = true }),
    once = true,
    callback = later,
  })
end

---Записать постоянный запрос под путём new (тот же — просто сохранить), старый файл стереть.
local function move(buf, new)
  local old = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
  -- диск регистра не различает: это тот же файл, и после :file запись дала бы E13
  local same = new:lower() == old:lower()
  vim.api.nvim_buf_call(buf, function()
    if same then
      return vim.cmd("silent update")
    end
    vim.cmd("silent keepalt file " .. vim.fn.fnameescape(new))
    vim.cmd("silent write")
  end)
  if not same then
    os.remove(old)
    -- :file оставляет незалистованный буфер со старым именем (keepalt не помогает),
    -- и в него вёл бы # — в файл, которого уже нет
    local stale = sql.find_buf(old)
    if stale and stale ~= buf then
      pcall(vim.api.nvim_buf_delete, stale, { force = true })
    end
  end
end

---Записать строку `-- sqlquery: conn/db` первой: прежнюю заменить, иначе вставить перед
---текстом.
local function write_header(buf, ctx)
  -- BOM в первой строке снимаем до вставки: иначе после неё он окажется во второй
  -- строке, и сервер ответит «near '?'». Второй BOM nvim сам не снимает — он остаётся в
  -- буфере текстом (см. sql.strip_bom)
  local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  local bare = sql.strip_bom(first)
  local lines = { sections.header(ctx) }
  if not bare:match(HEADER) then
    lines[2] = bare
  end
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, lines)
end

---Забыть базу дополнения, когда у буфера сменилась цель. Новую поставит mssql.complete
---на первой правке — асинхронно, а не здесь: с b:db дополнение пошло бы за таблицами
---синхронно и подвесило :SqlConn.
local function forget_db(buf)
  vim.b[buf].db = nil
  vim.b[buf].sqlcomplete_tried = nil
end

---Привязать буфер запроса к подключению и базе. b:sqlctx — та же переменная, что у окон
---с ответом (mssql.win): благодаря ей K, <leader>dr и новый <leader>dt отсюда
---идут в эту же базу, а не в ту, которую вычислили бы по имени буфера.
local function bind(buf, conn, database)
  local ctx = { file = "", conn = conn.name, db = database }
  vim.b[buf].sqlctx = ctx
  -- b:db прежней базы сбрасываем сами: attach_file на записи увидит уже новый b:sqlctx
  forget_db(buf)
  write_header(buf, ctx)
  -- сразу на диск: иначе смена подключения потерялась бы вместе с несохранённым
  -- буфером, а следующий запуск пошёл бы по старой строке
  local old = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
  local name = vim.fn.fnamemodify(old, ":t:r")
  -- папка прежняя: запрос переименовывается, а не переезжает
  move(buf, is_auto(name) and auto_path(vim.fs.dirname(old), conn.name, database, old, slug_of(name)) or old)
end

---Клавиши буфера запроса. Только здесь, а не в любом sql-буфере:
---«выполнить весь буфер» в файле процедуры означало бы :SqlDeploy, q в обычном файле
---занят под что угодно другое, а сменить подключение обычному файлу — значит
---перебить правила, по которым его выкладывают.
local function map_keys(buf)
  vim.keymap.set("n", "<leader>dx", "<cmd>SqlRun<cr>", { buf = buf, desc = "Выполнить запрос" })
  -- <F5> — одна клавиша на все режимы, чтобы не помнить, где какая; перекрывает
  -- глобальный <F5> из mssql.deploy, который в файле выкладывает. В insert через
  -- <leader> не дотянуться: <C-o><leader>dx не работает — триггер which-key съедает
  -- одноразовый normal-режим, и собранные клавиши допечатываются в буфер текстом.
  -- <cmd> выполняет запрос, не выходя из вставки и не сдвигая курсор.
  vim.keymap.set({ "n", "i" }, "<F5>", "<cmd>SqlRun<cr>", { buf = buf, desc = "Выполнить запрос" })
  vim.keymap.set(
    "n",
    "<leader>ds",
    "<cmd>SqlConn<cr>",
    { buf = buf, desc = "Сменить подключение запроса" }
  )
  -- q сохраняет запрос и закрывает его буфер совсем: он уже на диске, а висеть в
  -- bufferline после q ему незачем — вернуть можно через :SqlQueryFile <имя>.
  -- Пустой запрос (одна строка подключения) по q стирается с диска: его заводили и
  -- передумали, а в :SqlQueryFile <Tab> он только мешал бы. Непустой с автоматическим
  -- именем получает метку из запроса (M.slug) — conn@db~N потом не отличить друг от друга.
  vim.keymap.set("n", "q", function()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local empty = M.is_empty(lines)
    local path = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
    if not empty then
      local ctx = vim.b[buf].sqlctx or {}
      local name = vim.fn.fnamemodify(path, ":t:r")
      local slug = is_auto(name) and ctx.conn and ctx.db and M.slug(lines)
      move(buf, slug and auto_path(vim.fs.dirname(path), ctx.conn, ctx.db, path, slug) or path)
    end
    -- запрос открыт в текущем окне, а не в своём сплите — окно чужое, его не закрываем,
    -- а уходим на предыдущий буфер; если его нет — в пустой
    if not pcall(vim.cmd, "buffer #") then
      vim.cmd("enew")
    end
    if vim.api.nvim_get_current_buf() ~= buf then
      if empty then
        os.remove(path)
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      else
        -- :bdelete, а не wipe: так # из этого окна по-прежнему ведёт в запрос
        pcall(vim.cmd, "bdelete " .. buf)
      end
    end
  end, { buf = buf, desc = "Закрыть буфер запроса" })
end

---Постоянный запрос открыт (BufReadPost) или сохранён (BufWritePost — строку
---подключения могли поправить руками): привязать по первой строке.
---
---b:db здесь не ставим, его ставит mssql.complete на первой правке в insert: с b:db
---vim-dadbod-completion на FileType сразу идёт в базу за таблицами, а запросы из
---восстановленной сессии открываются на старте — когда нужен ли вообще этот запрос
---ещё неизвестно, а пароли из Credential Manager (config.sqldbs) ещё не дочитаны и
---sqlcmd спрашивает пароль.
function M.attach_file(buf)
  vim.b[buf].sqlquery = "file"
  map_keys(buf)
  -- без строки подключения — без привязки: :SqlRun спросит подключение
  local ctx = sections.parse_header(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]) or { file = "" }
  local old = vim.b[buf].sqlctx
  -- строку сменили — пусть дополнение привяжется заново, уже к новой. А на обычном
  -- сохранении не сбрасываем: иначе дополнение каждый раз шло бы на сервер
  if not old or old.conn ~= ctx.conn or old.db ~= ctx.db then
    forget_db(buf)
  end
  vim.b[buf].sqlctx = ctx
end

---Курсор — туда, где писать: в пустом запросе на первую строку после заголовка.
---Без startinsert: в новый буфер часто приходят вставить запрос (p) или сразу уйти
---дальше, и insert тогда приходилось каждый раз гасить <Esc>.
local function start_editing(buf, first_line)
  local lines = vim.api.nvim_buf_get_lines(buf, first_line - 1, -1, false)
  if #lines <= 1 and (lines[1] or "") == "" then
    -- второй строки может не быть: файл правили руками и оставили один заголовок. Не
    -- дописываем её — открытый файл сразу стал бы изменённым
    vim.api.nvim_win_set_cursor(0, { math.min(first_line, vim.api.nvim_buf_line_count(buf)), 0 })
  end
end

---Открыть файл постоянного запроса — в текущем окне: это рабочий файл, как любой
---другой, а не справка рядом с процедурой, как окно ответа.
local function open_path(path)
  -- закрытый (bdelete) запрос живёт дальше незалистованным со старым номером, и :edit
  -- вернул бы его — а bufferline сортирует по номеру, и вкладка встала бы левее
  -- текущего файла, хотя каждый новый встаёт справа. Стираем, чтобы номер был новый.
  local old = sql.find_buf(path)
  if old and not vim.bo[old].buflisted and not vim.bo[old].modified and vim.fn.bufwinid(old) == -1 then
    pcall(vim.api.nvim_buf_delete, old, { force = true })
  end
  sqlwin.leave_answer()
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  local ctx = vim.b[buf].sqlctx or {}
  start_editing(buf, sections.parse_header(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]) and 2 or 1)
  notify(("%s → %s/%s"):format(vim.fn.fnamemodify(path, ":t:r"), ctx.conn or "?", ctx.db or "?"))
end

---:SqlQueryFile [имя] — завести новый постоянный запрос к подключению текущего буфера
---(с ! — выбранному руками): `conn@db.sql`, а занято — `conn@db~N.sql`. С именем —
---файл с этим именем, у существующего подключение своё, из его первой строки.
function M.open_file(opts)
  if sql.many_cursors("SqlQuery") then
    return
  end
  local name = vim.trim(opts.args or ""):gsub("%.sql$", "")
  if name:find('[/\\:*?"<>|]') then
    return notify("недопустимое имя: " .. name, vim.log.levels.ERROR)
  end
  if name ~= "" then
    for _, dir in ipairs(dirs()) do
      if vim.uv.fs_stat(dir .. "/" .. name .. ".sql") then
        return open_path(dir .. "/" .. name .. ".sql")
      end
    end
  end
  -- до выбора: пока он открыт, текущим может стать другой буфер
  local dir = home_dir()
  -- без имени — всегда новый файл, а не прежний запрос к паре: <leader>dt жмут, чтобы
  -- начать запрос с чистого листа, а старые открываются по имени (:SqlQueryFile <Tab>)
  sections.pick(opts.bang, function(conn, database, file)
    local path = name ~= "" and (dir .. "/" .. name .. ".sql") or auto_path(dir, conn.name, database)
    if not vim.uv.fs_stat(path) then
      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ sections.header({ conn = conn.name, db = database }), "" }, path)
    end
    open_path(path)
  end)
end

---:SqlConn в обычном .sql-файле — записать ему цель первой строкой `-- sqlquery: conn/db`
---(или заменить прежнюю). Дальше по ней идут все команды без !, как у постоянного
---запроса (см. mssql.target.pinned): разовым скриптам вне репозитория правилам больше
---не за что зацепиться, и <leader>dd спрашивал подключение каждый раз. Строка в самом
---файле, а не в памяти nvim: видно, куда он уедет, и она переживает перезапуск.
---Файл не сохраняется — :SqlDeploy сохранит сам, а K и статус читают буфер.
local function pin(buf)
  local file = vim.api.nvim_buf_get_name(buf)
  if file == "" or vim.bo[buf].buftype ~= "" or not file:lower():match("%.sql$") then
    return notify("цель записывается только в .sql-файл", vim.log.levels.WARN)
  end
  local list = sql.connections(file)
  if #list == 0 then
    return notify(sql.NO_CONNECTIONS, vim.log.levels.ERROR)
  end
  local old = target.pinned(file)
  sql.select(list, "Цель файла — подключение:", function(conn)
    if not conn then
      return
    end
    target.choose_db(conn, { old and old.db }, function(db)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      write_header(buf, { conn = conn.name, db = db })
      -- статус и дополнение запомнили прежнюю цель — пусть возьмут новую
      vim.b[buf].sqltarget = nil
      forget_db(buf)
      notify(("файл теперь выкладывается в %s/%s"):format(conn.name, db))
    end)
  end, file)
end

---:SqlConn — сменить подключение и базу буфера запроса. База спрашивается следом:
---на другом сервере нужная база редко совпадает с прежней, а подставить её молча —
---значит выполнить запрос не там.
function M.switch()
  if sql.many_cursors("SqlQuery") then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  if not vim.b[buf].sqlquery then
    return pin(buf)
  end
  local ctx = vim.b[buf].sqlctx or {}
  local list = sql.connections("")
  if #list == 0 then
    return notify(sql.NO_CONNECTIONS, vim.log.levels.ERROR)
  end
  sql.select(list, "Подключение:", function(conn)
    if not conn then
      return
    end
    -- первой — прежняя база, если она есть на этом сервере
    target.choose_db(conn, { ctx.db }, function(db)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      bind(buf, conn, db)
      notify(("запрос теперь к %s/%s"):format(conn.name, db))
    end)
  end)
end

function M.setup()
  prune_after_startup()
  -- Глобально: <leader>dt должен заводить запрос откуда угодно, а не только из уже
  -- открытого .sql — иначе до базы приходится идти через :DBUI.
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { desc = desc })
  end
  map("n", "<leader>dt", "<cmd>SqlQueryFile<cr>", "Новый постоянный запрос к базе файла")
  -- в буфере запроса перекрыт своим (map_keys) — там это смена его подключения
  map(
    "n",
    "<leader>ds",
    "<cmd>SqlConn<cr>",
    "Цель файла: подключение и база первой строкой"
  )
  map(
    "n",
    "<leader>dT",
    "<cmd>SqlQueryFile!<cr>",
    "Новый постоянный запрос, выбрав подключение и базу"
  )

  vim.api.nvim_create_user_command("SqlQueryFile", M.open_file, {
    bang = true,
    nargs = "?",
    complete = function(arglead)
      return M.names(arglead)
    end,
    desc = "Открыть постоянный запрос к базе текущего файла или по имени (! — выбрать подключение и базу)",
  })
  vim.api.nvim_create_user_command("SqlConn", M.switch, {
    desc = "Сменить подключение и базу буфера запроса; в обычном .sql — записать цель первой строкой",
  })

  -- Постоянные запросы привязываются к подключению при каждом открытии, в том числе
  -- из восстановленной сессии: b:sqlctx в сессию не пишется, строка в файле — да.
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
    group = vim.api.nvim_create_augroup("sqlquery", { clear = true }),
    pattern = "*.sql",
    callback = function(ev)
      if M.is_query_file(ev.match) then
        M.attach_file(ev.buf)
      end
    end,
  })
end

return M
