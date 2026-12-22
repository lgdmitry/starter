-- :SqlQueryFile / :SqlRun — запрос рядом с процедурой и его выполнение.
--
-- Дырка, которую они закрывают: :SqlDeploy выкладывает файл целиком, :SqlDef/:SqlRows
-- показывают объект — а разового «а что вернёт вот этот select» не было, и приходилось
-- идти в :DBUI и там выбирать подключение руками.
--
-- Зачем не dadbod (:DB, <leader>S из vim-dadbod-ui): он зовёт sqlcmd вообще без -f
-- (autoload/db/adapter/sqlserver.vim), а без флага sqlcmd отдаёт вывод в ANSI-кодировке
-- консоли — то есть кириллица приезжает битой не в запросе, а в самом результате, и
-- поправить это в dadbod негде: он пишет байты вывода в файл и открывает его как буфер.
-- Здесь и вход (-f i:65001), и выход (mssql.conn.output_to_utf8) под нашим контролем,
-- а подключение с базой берутся те же, что у :SqlDeploy для этого файла.
--
-- Запрос — постоянный (b:sqlquery = "file"): файл в M.dir, он переживает перезапуск и
-- сессии. Подключение записано в нём первой строкой (`-- sqlquery: conn/db`) — b:sqlctx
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
--   <leader>dx   — выполнить выделенное (в визуальном режиме)
--   <leader>do   — выполнить файл (в визуальном — выделенное) и записать ответ в файл
--                  (:SqlExport [путь]; без пути он спрашивается, предложен <имя>.txt
--                  рядом) и открыть его в текущем окне
--   <leader>dO   — то же, но подключение и база спрашиваются
--   <leader>dc   — прервать выполняющийся sqlcmd (:SqlCancel, см. mssql.conn)
--   <leader>ds   — в обычном .sql: записать ему цель первой строкой `-- sqlquery: conn/db`,
--                  после чего <leader>dd и остальные идут туда без вопросов
--   <F5>         — то же, что <leader>dx, но и в режиме вставки (в буфере запроса;
--                  в остальных <F5> выкладывает файл, см. mssql.deploy)
-- В самом буфере запроса <leader>dx работает и в обычном режиме — на весь буфер,
-- <leader>ds (:SqlConn) меняет его подключение и базу, а q сохраняет и закрывает его
-- (ценой записи макросов: в запросе она нужна реже, чем закрыть его тем же движением,
-- что и ответ). С ! (:SqlQueryFile!, :SqlRun!) спрашиваются подключение и база.
-- Строка `-- sqlquery: conn/db` ниже первой начинает секцию со своим подключением —
-- :SqlRun и :SqlExport выполняют секции каждую там, а ответы показывают одним окном и
-- пишут в один файл (M.sections); :SqlDeploy такой файл не выкладывает. Строка внутри
-- комментария или литерала — не заголовок (M.headers).

local sql = require("mssql.conn")
local target = require("mssql.target")
local sqlwin = require("mssql.win")

local M = {}

---До скольких символов sqlcmd режет колонки в выводе (-y/-Y).
M.column_width = 255

---Где лежат постоянные запросы. Не в репозитории: там им пришлось бы жить в .gitignore
---каждого проекта, а запрос к dev-базе к коду проекта не относится.
M.dir = vim.fs.normalize(vim.fn.stdpath("data")) .. "/sqlquery"

---Где persistence.nvim держит сессии (его умолчание): запрос, открытый в сессии другого
---проекта, чистка тоже считает открытым.
M.session_dir = vim.fs.normalize(vim.fn.stdpath("state")) .. "/sessions"

local notify = sql.notifier("SqlQuery")

---Первая строка постоянного запроса: подключение и база. Файла, откуда запрос завели,
---в ней больше нет: подключения теперь общие (config.sqldbs), .env проекта искать не
---нужно. Хвост после базы у старых файлов (там был путь) просто пропускается.
---Шаблон — в mssql.target: та же строка задаёт цель и обычному .sql-файлу.
local HEADER = target.HEADER

function M.header(ctx)
  return ("-- sqlquery: %s/%s"):format(ctx.conn, ctx.db)
end

function M.parse_header(line)
  local conn, db = sql.strip_bom(line or ""):match(HEADER)
  if conn then
    -- file = "", а не nil: pick берёт ctx.file or имя буфера, а имя постоянного
    -- запроса — не файл проекта
    return { conn = conn, db = db, file = "" }
  end
end

---Постоянный ли это запрос — по пути, а не по b:sqlquery: вызывается из BufReadPost,
---когда переменных у буфера ещё нет.
function M.is_query_file(path)
  path = vim.fs.normalize(path):lower()
  local dir = M.dir:lower() .. "/"
  return path:sub(1, #dir) == dir and path:match("%.sql$") ~= nil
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
    if not (i == 1 and M.parse_header(line)) then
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
    if vim.trim(line) ~= "" and not (i == 1 and M.parse_header(line)) then
      return false
    end
  end
  return true
end

---Путь постоянного запроса к паре. self — сам переименовываемый файл: его имя не занято.
---slug — метка после `~`.
local function auto_path(conn, database, self, slug)
  local base = ("%s/%s@%s"):format(M.dir, conn, database) .. (slug and "~" .. slug or "")
  local path, n = base .. ".sql", 1
  -- диск регистронезависимый: dgsql_dev@Crocus и dgsql_dev@crocus — один файл
  while vim.uv.fs_stat(path) and path:lower() ~= (self or ""):lower() do
    n = n + 1
    path = ("%s~%d.sql"):format(base, n)
  end
  return path
end

---Имена постоянных запросов (без .sql) — для дополнения и списка.
function M.names(arglead)
  local out = {}
  for _, path in ipairs(vim.fn.glob(M.dir .. "/*.sql", false, true)) do
    local name = vim.fn.fnamemodify(path, ":t:r")
    if name:lower():find((arglead or ""):lower(), 1, true) == 1 then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

---Буфер с таким именем. Не bufnr(): тот понимает имя как шаблон, а в путях и именах
---подключений бывают его спецсимволы.
local function buf_by_name(name)
  name = vim.fs.normalize(name):lower()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.fs.normalize(vim.api.nvim_buf_get_name(buf)):lower() == name then
      return buf
    end
  end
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
  -- читает файл, а чужих swap накапливаются сотни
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
  for _, path in ipairs(vim.fn.glob(M.dir .. "/*.sql", false, true)) do
    local stat = vim.uv.fs_stat(path)
    local name = vim.fn.fnamemodify(path, ":t:r")
    -- сначала дешёвое: поиск буфера — перебор всех открытых, а файлов в каталоге сотни
    if stat and stat.mtime.sec < since and auto_prefix(name) then
      local buf = buf_by_name(path)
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
    local stale = buf_by_name(old)
    if stale and stale ~= buf then
      pcall(vim.api.nvim_buf_delete, stale, { force = true })
    end
  end
end

---Привязать буфер запроса к подключению и базе. b:sqlctx — та же переменная, что у окон
---с ответом (mssql.win): благодаря ей K, <leader>dr и новый <leader>dt отсюда
---идут в эту же базу, а не в ту, которую вычислили бы по имени буфера.
local function bind(buf, conn, database)
  local ctx = { file = "", conn = conn.name, db = database }
  vim.b[buf].sqlctx = ctx
  -- b:db прежней базы сбрасываем сами: attach_file на записи увидит уже новый b:sqlctx.
  -- Новую поставит mssql.complete на первой правке — асинхронно, а не здесь: с b:db
  -- дополнение пошло бы за таблицами синхронно и подвесило :SqlConn
  vim.b[buf].db = nil
  vim.b[buf].sqlcomplete_tried = nil
  local header = M.header(ctx)
  -- BOM в первой строке снимаем до вставки: иначе после неё он окажется во второй
  -- строке, и сервер ответит «near '?'» (см. export_lines)
  local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  local bare = sql.strip_bom(first)
  if M.parse_header(bare) then
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { header })
  else
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { header, bare })
  end
  -- сразу на диск: иначе смена подключения потерялась бы вместе с несохранённым
  -- буфером, а следующий запуск пошёл бы по старой строке
  local old = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
  local name = vim.fn.fnamemodify(old, ":t:r")
  move(buf, is_auto(name) and auto_path(conn.name, database, old, slug_of(name)) or old)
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
      move(buf, slug and auto_path(ctx.conn, ctx.db, path, slug) or path)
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
  local ctx = M.parse_header(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]) or { file = "" }
  local old = vim.b[buf].sqlctx
  -- строку сменили — пусть дополнение привяжется заново, уже к новой. А на обычном
  -- сохранении не сбрасываем: иначе дополнение каждый раз шло бы на сервер
  if not old or old.conn ~= ctx.conn or old.db ~= ctx.db then
    vim.b[buf].db = nil
    vim.b[buf].sqlcomplete_tried = nil
  end
  vim.b[buf].sqlctx = ctx
end

---Спросить базу на сервере подключения. Первыми — preferred (если они есть на этом
---сервере), за ними база из URL, дальше все остальные базы сервера.
local function choose_db(conn, preferred, cb)
  local names, err = target.databases(conn)
  if not names then
    return notify(err, vim.log.levels.ERROR)
  end
  local known = {}
  for _, db in ipairs(names) do
    known[db:lower()] = db
  end
  local order, seen = {}, {}
  local function add(db)
    if db and db ~= "" and not seen[db:lower()] then
      seen[db:lower()] = true
      order[#order + 1] = db
    end
  end
  -- база из URL — не выбор, а то, что записали в config.sqldbs; правила файла и
  -- прежняя база буфера говорят о намерении больше, поэтому она после них
  local url_db = sql.url_db(conn)
  for _, db in ipairs(preferred) do
    if db:lower() ~= url_db:lower() then
      add(known[db:lower()])
    end
  end
  add(url_db)
  for _, db in ipairs(names) do
    add(db)
  end
  if #order == 0 then
    return notify("на " .. conn.name .. " не нашлось баз", vim.log.levels.ERROR)
  end
  vim.ui.select(order, { prompt = ("База на %s:"):format(conn.name) }, function(db)
    if db then
      cb(db)
    end
  end)
end

---Куда идти: в запросе и в окне ответа — ровно то, к чему они привязаны, иначе как
---у :SqlDeploy. С ! после подключения спрашивается и база: подключение в
---config.sqldbs одно на сервер, и выбрать его — ещё не значит выбрать базу (раньше
---в .env на каждую базу было своё подключение, и выбор подключения её и задавал).
local function pick(bang, cb)
  target.pick({
    ctx = vim.b.sqlctx,
    file = vim.api.nvim_buf_get_name(0),
    bang = bang,
    prompt = "Запрос к:",
    title = "SqlQuery",
    url_fallback = true,
  }, function(conn, dbs, file)
    if not bang then
      return cb(conn, dbs[1], file)
    end
    choose_db(conn, dbs, function(db)
      cb(conn, db, file)
    end)
  end)
end

---Курсор — туда, где писать: в пустом запросе на первую строку после заголовка.
---Без startinsert: в новый буфер часто приходят вставить запрос (p) или сразу уйти
---дальше, и insert тогда приходилось каждый раз гасить <Esc>.
local function start_editing(buf, first_line)
  local lines = vim.api.nvim_buf_get_lines(buf, first_line - 1, -1, false)
  if #lines <= 1 and (lines[1] or "") == "" then
    vim.api.nvim_win_set_cursor(0, { first_line, 0 })
  end
end

---Открыть файл постоянного запроса — в текущем окне: это рабочий файл, как любой
---другой, а не справка рядом с процедурой, как окно ответа.
local function open_path(path)
  -- закрытый (bdelete) запрос живёт дальше незалистованным со старым номером, и :edit
  -- вернул бы его — а bufferline сортирует по номеру, и вкладка встала бы левее
  -- текущего файла, хотя каждый новый встаёт справа. Стираем, чтобы номер был новый.
  local old = buf_by_name(path)
  if old and not vim.bo[old].buflisted and not vim.bo[old].modified and vim.fn.bufwinid(old) == -1 then
    pcall(vim.api.nvim_buf_delete, old, { force = true })
  end
  sqlwin.leave_answer()
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  local ctx = vim.b[buf].sqlctx or {}
  start_editing(buf, M.parse_header(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]) and 2 or 1)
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
  if name ~= "" and vim.uv.fs_stat(M.dir .. "/" .. name .. ".sql") then
    return open_path(M.dir .. "/" .. name .. ".sql")
  end
  -- без имени — всегда новый файл, а не прежний запрос к паре: <leader>dt жмут, чтобы
  -- начать запрос с чистого листа, а старые открываются по имени (:SqlQueryFile <Tab>)
  pick(opts.bang, function(conn, database, file)
    local path = name ~= "" and (M.dir .. "/" .. name .. ".sql") or auto_path(conn.name, database)
    if not vim.uv.fs_stat(path) then
      vim.fn.mkdir(M.dir, "p")
      vim.fn.writefile({ M.header({ conn = conn.name, db = database }), "" }, path)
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
    choose_db(conn, { old and old.db }, function(db)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      -- второй BOM остаётся в первой строке текстом (см. sql.strip_bom): уехав во вторую
      -- строку под новую, он оказался бы посреди файла, и сервер ответил бы «near '?'»
      local first = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      local bare = sql.strip_bom(first)
      local lines = { M.header({ conn = conn.name, db = db }) }
      if not bare:match(HEADER) then
        lines[2] = bare
      end
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, lines)
      -- статус и дополнение запомнили прежнюю цель — пусть возьмут новую
      vim.b[buf].sqltarget = nil
      vim.b[buf].db = nil
      vim.b[buf].sqlcomplete_tried = nil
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
    choose_db(conn, { ctx.db }, function(db)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      bind(buf, conn, db)
      notify(("запрос теперь к %s/%s"):format(conn.name, db))
    end)
  end)
end

---Заголовки `-- sqlquery:` файла: номер строки → цель. Строка, продолжающая начатое выше
---(блочный комментарий, литерал, имя в скобках или кавычках), — не заголовок: иначе
---закомментированная секция выполнилась бы на своём подключении. Незакрытое прячет всё
---под собой — сервер такой пакет всё равно отвергнет целиком.
---@param lines string[] файл целиком: по куску не узнать, открыт ли комментарий
---@return table<integer, table>
function M.headers(lines)
  local found, last = {}, 1
  for i, line in ipairs(lines) do
    found[i] = M.parse_header(line)
    if found[i] then
      last = i
    end
  end
  -- разбор только когда есть что проверять и только до последней похожей строки:
  -- обычный файл бывает на десятки тысяч строк, а заголовков в нём нет
  if last == 1 then
    return found
  end
  local head = {}
  for i = 1, last do
    -- "\n" внутри строки буфера — это NUL: как есть он сдвинул бы номера строк
    head[i] = (lines[i]:gsub("\n", " "))
  end
  -- require здесь: sqlkit — другой плагин, и порядок их загрузки нам не известен
  local token = require("sqlkit.token")
  -- запись токенизатора — строка файла вместе с теми, что заняты начатым в ней токеном
  for _, rec in ipairs(token.tokenize(table.concat(head, "\n"), 4)) do
    for i = rec.first + 1, rec.last do
      found[i] = nil
    end
  end
  return found
end

---Строки буфера и диапазон команды. С выделением (opts.region, по элементу на строку
---диапазона) — ещё и копия, где эти строки урезаны до выделенного. Строки заголовков
---остаются целыми: обрезанный «-- sqlquery: dgsql_test/dat» увёл бы запрос не туда, а
---остаток заголовка без «--» уехал бы на сервер текстом.
---@return string[] all, integer line1, integer line2, string[] text
local function command_range(opts)
  local all = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local line1, line2 = 1, #all
  if opts.range > 0 then
    line1, line2 = opts.line1, opts.line2
  end
  local text = all
  if opts.region then
    local headers = M.headers(all)
    text = vim.list_extend({}, all)
    for i, s in ipairs(opts.region) do
      local n = line1 + i - 1
      if not headers[n] then
        text[n] = s
      end
    end
  end
  return all, line1, line2, text
end

---Секции строк line1..line2 буфера: заголовок `-- sqlquery: conn/db` (M.headers)
---начинает новую, и до следующего заголовка запрос идёт туда — так в одном файле
---держат один и тот же запрос к dev и test и сравнивают ответы. Диапазон с середины
---секции берёт цель ближайшего заголовка выше. Строка заголовка в запрос не попадает,
---пустые секции выкидываются.
---text — те же строки с урезанными по выделению: из них берётся запрос, а заголовки
---ищутся в all — по целым строкам.
---@return { ctx: table?, line: integer, lines: string[] }[] ctx = nil — заголовка выше
---нет (цель по обычным правилам); line — строка заголовка (0 — без него)
function M.sections(all, line1, line2, text)
  local headers = M.headers(all)
  text = text or all
  local cur = { line = 0, lines = {} }
  for i = line1, 1, -1 do
    local ctx = headers[i]
    if ctx then
      cur = { ctx = ctx, line = i, lines = {} }
      break
    end
  end
  local list = { cur }
  for i = line1, line2 do
    local ctx = headers[i]
    if ctx then
      if i ~= cur.line then
        cur = { ctx = ctx, line = i, lines = {} }
        list[#list + 1] = cur
      end
    else
      cur.lines[#cur.lines + 1] = text[i]
    end
  end
  return vim.tbl_filter(function(s)
    return vim.trim(table.concat(s.lines, "\n")) ~= ""
  end, list)
end

---Есть ли среди секций заголовок ниже первой строки (тогда цели у них свои) и есть ли
---текст без заголовка — ему цель ещё надо выбрать.
---@return boolean split
---@return boolean bare
local function split_state(sections)
  local split, bare = false, false
  for _, s in ipairs(sections) do
    split = split or s.line > 1
    bare = bare or not s.ctx
  end
  return split, bare
end

---Номер первой строки-заголовка ниже первой; nil — файл целиком идёт в одно место.
---Для mssql.deploy: секции он не выполняет и такой файл не выкладывает.
---@return integer?
function M.section_below(lines)
  local headers = M.headers(lines)
  for i = 2, #lines do
    if headers[i] then
      return i
    end
  end
end

---Проставить секциям s.conn и s.db; default — для секции без заголовка.
---Подключения проверяем все сразу: выполнить половину и споткнуться на опечатке во
---втором заголовке хуже, чем не начинать.
---@return boolean ok
local function resolve_sections(sections, file, default)
  local list = sql.connections(file)
  for _, s in ipairs(sections) do
    if s.ctx then
      s.conn, s.db = sql.by_name(list, s.ctx.conn), s.ctx.db
      if not s.conn then
        notify(("нет подключения %s (строка %d)"):format(s.ctx.conn, s.line), vim.log.levels.ERROR)
        return false
      end
    else
      s.conn, s.db = default.conn, default.db
    end
  end
  return true
end

---Готовые части запроса: что и на какой сервер уйдёт — для :SqlRun, :SqlExport и
---выгрузки пачкой это решается здесь. Заголовки ниже первой строки — по части на секцию,
---иначе (и с bang: заголовки не в счёт) весь текст идёт в одно выбранное место.
---req.pick(bang, cb(conn, database, file)) спрашивает, куда идти; req.file — файл, по
---которому ищут подключения секций; req.fail — подключение секции не нашлось.
---@param req { all: string[], line1: integer, line2: integer, text: string[]?, bang: boolean?, file: string, pick: function, fail: function? }
---@param cb fun(parts: { conn: table, db: string, lines: string[] }[], file: string, sectioned: boolean)
local function resolve_parts(req, cb)
  local sections = M.sections(req.all, req.line1, req.line2, req.text)
  local split, bare = split_state(sections)
  if split and not req.bang then
    local function go(default)
      if resolve_sections(sections, req.file, default) then
        return cb(sections, req.file, true)
      end
      if req.fail then
        req.fail()
      end
    end
    if not bare then
      return go()
    end
    -- текст до первого заголовка (в файле без заголовка в первой строке) — туда же,
    -- куда пошёл бы весь файл
    return req.pick(false, function(conn, database)
      go({ conn = conn, db = database })
    end)
  end
  req.pick(req.bang, function(conn, database, file)
    local lines = vim.list_slice(req.text or req.all, req.line1, req.line2)
    cb({ { conn = conn, db = database, lines = lines } }, file or req.file, false)
  end)
end

---Ответы секций одним текстом — каждый под своим заголовком, чтобы было видно, откуда.
---@param parts { conn: table, db: string, text: string }[]
local function join_answers(parts)
  local out = {}
  for _, p in ipairs(parts) do
    out[#out + 1] = M.header({ conn = p.conn.name, db = p.db })
    out[#out + 1] = (p.text:gsub("%s+$", "")) .. "\n"
  end
  return table.concat(out, "\n")
end

---Выполнить секции по очереди, каждую на своём подключении, и показать ответы одним
---окном. По очереди, а не разом: крутилка одна, и <leader>dc обрывает цепочку целиком
---(после отмены колбэк sql.run не зовётся, и следующая секция не стартует).
local function run_sections(sections, file)
  local answers, origin = {}, sqlwin.origin()
  local function step(i)
    local s = sections[i]
    if not s then
      local first = sections[1]
      return sqlwin.show({
        kind = "query",
        title = ("запрос @ %d секций"):format(#sections),
        text = join_answers(answers),
        ctx = { file = file, conn = first.conn.name, db = first.db },
        filetype = "",
        bottom = true,
        origin = origin,
      })
    end
    sql.run({
      conn = s.conn,
      db = s.db,
      lines = s.lines,
      opts = { width = 8000, trunc = M.column_width },
      progress = ("выполняется на %s/%s (%d из %d)… (<leader>dc — отменить)"):format(
        s.conn.name,
        s.db,
        i,
        #sections
      ),
      title = "SqlQuery",
    }, function(code, text)
      if code ~= 0 then
        notify(("sqlcmd вернул %d (%s/%s)"):format(code, s.conn.name, s.db), vim.log.levels.ERROR)
      end
      answers[#answers + 1] = { conn = s.conn, db = s.db, text = text }
      step(i + 1)
    end)
  end
  step(1)
end

---Файл, по которому ищут подключения секций: у окна и запроса — из b:sqlctx.
local function source_file()
  return (vim.b.sqlctx or {}).file or vim.api.nvim_buf_get_name(0)
end

---:SqlRun — выполнить буфер целиком или строки диапазона; клавиши visual зовут её с
---точным выделенным текстом (opts.region, см. run_selection).
---Есть заголовки `-- sqlquery:` ниже первой строки — по секциям (M.sections), каждая
---на своём подключении; с ! заголовки не в счёт, всё уходит туда, куда выбрали.
function M.run(opts)
  if sql.many_cursors("SqlQuery") then
    return
  end
  if not sql.ensure("SqlQuery") then
    return
  end
  local all, line1, line2, text = command_range(opts)
  local lines = vim.list_slice(text, line1, line2)
  if vim.trim(table.concat(lines, "\n")) == "" then
    return notify("нечего выполнять", vim.log.levels.WARN)
  end

  local req = { all = all, line1 = line1, line2 = line2, text = text, bang = opts.bang }
  req.file, req.pick = source_file(), pick
  resolve_parts(req, function(parts, file, sectioned)
    if sectioned then
      return run_sections(parts, file)
    end
    local conn, database = parts[1].conn, parts[1].db
    local origin = sqlwin.origin()
    sql.run({
      conn = conn,
      db = database,
      lines = parts[1].lines,
      opts = { width = 8000, trunc = M.column_width },
      -- не разовое уведомление, а живущее до ответа: запрос может думать десятки
      -- секунд, и всё это время единственный признак работы — эта крутилка
      progress = ("выполняется на %s/%s… (<leader>dc — отменить)"):format(conn.name, database),
      title = "SqlQuery",
    }, function(code, text)
      if code ~= 0 then
        notify(("sqlcmd вернул %d (%s/%s)"):format(code, conn.name, database), vim.log.levels.ERROR)
      end
      sqlwin.show({
        kind = "query",
        title = ("запрос @ %s/%s"):format(conn.name, database),
        text = text,
        ctx = { file = file, conn = conn.name, db = database },
        filetype = "",
        bottom = true,
        origin = origin,
      })
    end)
  end)
end

---Куда выгружать по умолчанию: рядом с файлом, то же имя с .txt; у буфера без файла —
---в текущий каталог.
function M.export_path(bufname)
  if bufname ~= "" and not bufname:match("^%a[%w+.-]+://") then
    local stem = vim.fn.fnamemodify(bufname, ":r")
    local path = stem .. ".txt"
    -- у буфера .txt предложенным вышел бы он сам
    if path:lower() == bufname:lower() then
      return stem .. ".export.txt"
    end
    return path
  end
  return vim.fs.normalize(vim.uv.cwd()) .. "/export.txt"
end

---Флаги sqlcmd для выгрузки: таблица, как в окне ответа, но колонки режутся на 8000, а
---не на M.column_width. CSV нет сознательно: sqlcmd не берёт значения в кавычки, а NULL
---в узкой колонке обрезает (NUL).
M.export_opts = { width = 65535, trunc = 8000 }

---Вывод sqlcmd для файла: без хвостовых пустых строк.
---@return string[]
function M.export_text(text)
  local lines = vim.split(text, "\n", { plain = true })
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    lines[#lines] = nil
  end
  return lines
end

---Текст скрипта к выгрузке: второй BOM остаётся в первой строке текстом (см. sql.strip_bom).
---В начале входа sqlcmd его съедает, а после вставленной строки он — «Incorrect syntax
---near '?'». SET NOCOUNT — без «(N rows affected)»: в таблице они только мешают.
local function export_lines(lines)
  lines = vim.list_extend({}, lines)
  lines[1] = lines[1] and sql.strip_bom(lines[1])
  return vim.list_extend({ "SET NOCOUNT ON;" }, lines)
end

---Создать папку и записать файл. Нет прав или путь занят файлом — это исключение,
---которое оборвало бы выгрузку пачкой посередине.
---@return string? err
local function write_file(path, lines)
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile(lines, path)
  end)
  if not ok then
    -- путь к lua-файлу перед кодом ошибки пользователю ни к чему
    return tostring(err):match("E%d+:[^\n]*") or tostring(err)
  end
end

---Выполнить части по очереди и записать ответы в path одним файлом: часть — секция со
---своим подключением или весь текст целиком. Одна часть — в файле только её ответ,
---несколько — каждый под строкой заголовка, как в окне :SqlRun. Ошибка sqlcmd в любой —
---дальше не идём и файл не трогаем, всё пришедшее — в окне: половина ответов в файле
---выглядела бы как полная выгрузка. Отмена обрывает цепочку: колбэк не зовётся.
---Не записался сам файл — ответ тоже в окне, чтобы не пропал.
---done(true, origin) — файл записан; origin — откуда выгрузку запустили (sqlwin.origin).
---@param parts { conn: table, db: string, lines: string[] }[]
local function export_to(parts, path, file, done)
  local answers, origin = {}, sqlwin.origin()
  local function output()
    return #parts == 1 and answers[1].text or join_answers(answers)
  end
  local function show_answer(conn, database)
    sqlwin.show({
      kind = "query",
      title = ("выгрузка @ %s/%s"):format(conn.name, database),
      text = output(),
      ctx = { file = file, conn = conn.name, db = database },
      filetype = "",
      bottom = true,
      origin = origin,
    })
  end
  local function step(i)
    local part = parts[i]
    if not part then
      local last = parts[#parts]
      local err = write_file(path, M.export_text(output()))
      if err then
        notify(("%s не записан: %s"):format(vim.fn.fnamemodify(path, ":t"), err), vim.log.levels.ERROR)
        show_answer(last.conn, last.db)
        return done(false)
      end
      notify(
        ("%s → %s"):format(#parts == 1 and (last.conn.name .. "/" .. last.db) or (#parts .. " секций"), path)
      )
      return done(true, origin)
    end
    local conn, database = part.conn, part.db
    sql.run({
      conn = conn,
      db = database,
      lines = export_lines(part.lines),
      opts = M.export_opts,
      progress = ("выгрузка с %s/%s… (<leader>dc — отменить)"):format(conn.name, database),
      title = "SqlExport",
    }, function(code, text)
      answers[#answers + 1] = { conn = conn, db = database, text = text }
      if code ~= 0 then
        notify(
          ("sqlcmd вернул %d (%s/%s), %s не записан"):format(
            code,
            conn.name,
            database,
            vim.fn.fnamemodify(path, ":t")
          ),
          vim.log.levels.ERROR
        )
        show_answer(conn, database)
        return done(false)
      end
      step(i + 1)
    end)
  end
  step(1)
end

---Показать файл выгрузки: уже открытый — перечитать (иначе в буфере остаётся прошлый
---ответ), видимый — просто перейти в его окно, иначе — в текущем окне, без сплита:
---выгрузку открывают читать целиком (она широкая), а не сверять с запросом, и
---вертикальный сплит её только резал. К запросу возвращаются через <C-o> / bufferline.
---Ушедшего, пока шёл запрос (sqlwin.has_left), никуда не переносим: файл только
---появляется в списке буферов.
local function show_export(path, origin)
  local left = sqlwin.has_left(origin)
  local buf = buf_by_name(path)
  if buf and vim.api.nvim_buf_is_loaded(buf) then
    -- checktime не замечает файл, переписанный в тот же момент с тем же размером, а
    -- :edit! перечитывает всегда. С несохранёнными правками — checktime: он спросит,
    -- а :edit! молча бы их выбросил
    if vim.bo[buf].modified then
      vim.cmd("checktime " .. buf)
    else
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent edit!")
      end)
    end
  end
  if left then
    vim.bo[buf or vim.fn.bufadd(path)].buflisted = true
    return
  end
  local win = buf and vim.fn.bufwinid(buf) or -1
  if win ~= -1 then
    return vim.api.nvim_set_current_win(win)
  end
  sqlwin.leave_answer()
  vim.cmd.edit(vim.fn.fnameescape(path))
end

---Строки файла как их видит nvim: открытый — из буфера (с несохранёнными правками),
---иначе загружаем буфером, а не readfile — так текст приходит уже перекодированным
---по fileencodings, а не сырыми байтами cp1251.
local function file_lines(path)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

---Путь выгрузки для файла: предлагается M.export_path, можно поправить. Относительный
---ввод отсчитывается от папки файла, а не от cwd: выгрузка «рядом» — основной сценарий,
---и относительный путь от cwd в пачке дал бы файлы в разных местах. Пустой ввод и Esc —
---файл пропускается, без выгрузки.
---@param src string
---@param cb fun(path: string|nil)
local function ask_path(default, base, cb)
  vim.ui.input({
    prompt = "Путь файла: ",
    default = default,
    completion = "file",
  }, function(input)
    input = input and vim.trim(input) or ""
    if input == "" then
      return cb(nil)
    end
    -- «~/…» тоже полный путь, его раскрывает normalize
    local absolute = input:match("^%a:[/\\]") or input:match("^[/\\]") or input:match("^~[/\\]")
    cb(vim.fs.normalize(absolute and input or vim.fs.joinpath(base, input)))
  end)
end

---:SqlExport [путь] — выполнить буфер (или диапазон) и записать ответ в файл, а не в
---окно, и открыть его рядом. Подключение и секции — как у :SqlRun. Без пути он
---спрашивается, как «Save As»: предложен <имя>.txt рядом, Esc — отмена. Подтверждения
---перезаписи нет сознательно: повторная выгрузка в тот же файл — обычный сценарий, а не
---случайность. Явный путь не спрашивается — команда остаётся пригодной для скриптов.
function M.export(opts)
  if sql.many_cursors("SqlExport") then
    return
  end
  if not sql.ensure("SqlExport") then
    return
  end
  local all, line1, line2, text = command_range(opts)
  local lines = vim.list_slice(text, line1, line2)
  if vim.trim(table.concat(lines, "\n")) == "" then
    return notify("нечего выполнять", vim.log.levels.WARN)
  end
  local function run(path)
    local req = { all = all, line1 = line1, line2 = line2, text = text, bang = opts.bang }
    req.file, req.pick = source_file(), pick
    resolve_parts(req, function(parts, file)
      export_to(parts, path, file, function(ok, origin)
        if ok then
          show_export(path, origin)
        end
      end)
    end)
  end
  local arg = vim.trim(opts.args or "")
  if arg ~= "" then
    return run(vim.fs.normalize(vim.fn.fnamemodify(arg, ":p")))
  end
  local default = M.export_path(vim.api.nvim_buf_get_name(0))
  ask_path(default, vim.fs.dirname(default), function(path)
    if path then
      run(path)
    end
  end)
end

---Сохранить ответ из текущего окна ответа в файл (<leader>dO там). Буфер nofile, так что
---:w в нём не работает. Путь предлагается как у выгрузки: <имя>.txt рядом с файлом-источником
---(у ответа без файла — export.txt в cwd), относительный ввод — от той же папки.
function M.save_answer()
  local buf = vim.api.nvim_get_current_buf()
  local src = (vim.b[buf].sqlctx or {}).file or ""
  local base = src ~= "" and vim.fs.dirname(vim.fs.normalize(src)) or vim.fs.normalize(vim.uv.cwd())
  ask_path(M.export_path(src), base, function(path)
    if not path then
      return
    end
    if
      vim.uv.fs_stat(path) and vim.fn.confirm("Перезаписать " .. path .. "?", "&Да\n&Нет", 2) ~= 1
    then
      return
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local err = write_file(path, M.export_text(table.concat(lines, "\n")))
    if err then
      return notify(("%s не записан: %s"):format(vim.fn.fnamemodify(path, ":t"), err), vim.log.levels.ERROR)
    end
    notify(("ответ → %s"):format(path))
  end)
end

---Выгрузить пачку файлов из пикера (<leader>do): каждый — в свой .txt рядом, как
---:SqlExport в самом файле, но без открытия ответов: из пикера выгружают пачкой, и
---десяток сплитов только мешал бы. Подключение — по правилам каждого файла, а с
---pick — одно, спрошенное раз на всю пачку. По очереди, а не разом: прогресс и
---<leader>dc рассчитаны на один sqlcmd.
---@param files string[]
---@param opts? { pick: boolean? }
function M.export_files(files, opts)
  opts = opts or {}
  if not sql.ensure("SqlExport") then
    return
  end
  local sqls, skipped = {}, {}
  for _, path in ipairs(files) do
    path = vim.fs.normalize(path)
    if vim.fn.isdirectory(path) == 0 and path:lower():match("%.sql$") then
      sqls[#sqls + 1] = path
    else
      skipped[#skipped + 1] = vim.fn.fnamemodify(path, ":t")
    end
  end
  if #skipped > 0 then
    notify("не .sql, пропущено: " .. table.concat(skipped, ", "), vim.log.levels.WARN)
  end
  if #sqls == 0 then
    return
  end

  -- chosen — подключение и база, спрошенные с opts.pick: одни на всю пачку
  local failed, chosen = {}, nil
  local function step(i)
    if i > #sqls then
      if #sqls > 1 then
        notify(
          #failed == 0 and ("выгружено файлов: %d"):format(#sqls)
            or ("не выгрузилось %d из %d: %s"):format(#failed, #sqls, table.concat(failed, ", ")),
          #failed == 0 and vim.log.levels.INFO or vim.log.levels.ERROR
        )
      end
      return
    end
    local src = sqls[i]
    local lines = file_lines(src)
    if vim.trim(table.concat(lines, "\n")) == "" then
      failed[#failed + 1] = vim.fn.fnamemodify(src, ":t")
      return step(i + 1)
    end
    ask_path(M.export_path(src), vim.fs.dirname(src), function(path)
      if not path then
        return step(i + 1)
      end
      local function fail()
        failed[#failed + 1] = vim.fn.fnamemodify(src, ":t")
        step(i + 1)
      end
      local function pick_target(bang, cb)
        if chosen then
          return cb(chosen.conn, chosen.db)
        end
        target.pick({
          file = src,
          bang = bang,
          prompt = "Выгрузка с:",
          title = "SqlExport",
          url_fallback = true,
        }, function(conn, dbs)
          if not bang then
            return cb(conn, dbs[1])
          end
          choose_db(conn, dbs, function(db)
            chosen = { conn = conn, db = db }
            cb(conn, db)
          end)
        end)
      end
      -- bang = opts.pick: выбранное руками, как у :SqlRun!, заголовков не слушает
      local req = { all = lines, line1 = 1, line2 = #lines, bang = opts.pick }
      req.file, req.pick, req.fail = src, pick_target, fail
      resolve_parts(req, function(parts)
        export_to(parts, path, src, function(ok)
          if not ok then
            return fail()
          end
          step(i + 1)
        end)
      end)
    end)
  end
  step(1)
end

---Выполнить command (M.run или M.export) по выделению. Диапазон :'<,'> — всегда целые
---строки: из «delete … /* */ select 1» с выделенным select выполнялся и delete. Поэтому
---клавиши берут сам выделенный текст, а команды, набранные руками, построчные.
local function run_selection(command, bang)
  local mode = vim.fn.mode()
  local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
  local kind = mode
  -- `$` в блоке тянет выделение до конца каждой строки, а по двум углам этого не видно:
  -- без ширины длинные строки обрезались бы по той, где курсор, — delete ушёл бы без where
  if mode == "\22" and vim.fn.winsaveview().curswant == vim.v.maxcol then
    -- ширина — по самой длинной строке: getregion прибавляет её к левой колонке блока, и
    -- заведомо огромное число вроде v:maxcol переполняется («string length overflow»)
    local width = 1
    for _, line in ipairs(vim.fn.getline(math.min(from[2], to[2]), math.max(from[2], to[2]))) do
      width = math.max(width, vim.fn.strdisplaywidth(line))
    end
    kind = mode .. width
  end
  local region = vim.fn.getregion(from, to, { type = kind })
  -- выходим из visual: метки '< и '> остаются, а окно ответа открывается из normal
  vim.cmd("normal! \27")
  command({
    range = 2,
    line1 = math.min(from[2], to[2]),
    line2 = math.max(from[2], to[2]),
    region = region,
    bang = bang,
    args = "",
  })
end

function M.setup()
  prune_after_startup()
  -- Глобально: <leader>dt должен заводить запрос откуда угодно, а не только из уже
  -- открытого .sql — иначе до базы приходится идти через :DBUI.
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { desc = desc })
  end
  local function visual(command, bang)
    return function()
      run_selection(command, bang or false)
    end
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
  map("x", "<leader>dx", visual(M.run), "Выполнить выделенный запрос")
  map("x", "<F5>", visual(M.run), "Выполнить выделенный запрос")
  map(
    "n",
    "<leader>do",
    "<cmd>SqlExport<cr>",
    "Выполнить файл, ответ — в файл (спросит путь)"
  )
  map(
    "x",
    "<leader>do",
    visual(M.export),
    "Выполнить выделенное, ответ — в файл (спросит путь)"
  )
  -- как <leader>dD/<leader>dT: заглавная — выбрать подключение и базу руками
  map(
    "n",
    "<leader>dO",
    "<cmd>SqlExport!<cr>",
    "Выгрузить ответ, выбрав подключение и базу"
  )
  map(
    "x",
    "<leader>dO",
    visual(M.export, true),
    "Выгрузить выделенное, выбрав подключение и базу"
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
  vim.api.nvim_create_user_command("SqlRun", M.run, {
    bang = true,
    range = true,
    desc = "Выполнить буфер или выделение через sqlcmd (! — выбрать подключение и базу)",
  })
  vim.api.nvim_create_user_command("SqlSave", M.save_answer, {
    desc = "Сохранить ответ из окна ответа в файл (путь спрашивается)",
  })
  vim.api.nvim_create_user_command("SqlExport", M.export, {
    bang = true,
    range = true,
    nargs = "?",
    complete = "file",
    desc = "Выполнить буфер или выделение, ответ записать в файл (по умолчанию рядом <имя>.txt; ! — выбрать подключение и базу)",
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
