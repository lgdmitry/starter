-- Как позвать sqlcmd: подключения, аутентификация, кодировки, флаги.
-- Куда именно идти для конкретного файла — отдельно, в mssql.target.
--
-- Подключения — g:dbs из config.sqldbs (плюс DB_UI_* из .env проекта, если он есть),
-- логин и пароль — из окружения (SQLCMDUSER и прочие).

local M = {}

---Подключений два источника, и сообщение называет оба.
M.NO_CONNECTIONS = "нет подключений: ни в lua/config/sqldbs.lua, ни DB_UI_* в .env проекта"

function M.notify(msg, level, title, id)
  vim.notify(msg, level or vim.log.levels.INFO, { title = title or "SQL", id = id })
end

---notify с постоянным заголовком — по одной обёртке на команду.
function M.notifier(title)
  return function(msg, level)
    M.notify(msg, level, title)
  end
end

---Индикатор «идёт запрос»: обычное уведомление гаснет через пару секунд, а sqlcmd
---на тяжёлой выборке думает и полминуты — всё это время непонятно, идёт что-то или
---уже ничего. Уведомление с крутилкой держится ровно пока живёт процесс.
local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local progress_seq = 0

---@return fun() stop погасить индикатор; вызывать в основном цикле
---@return fun(msg: string) update сменить текст, не заводя второе уведомление
function M.progress(msg, title)
  local function update(new)
    msg = new
  end
  -- Snacks.notifier умеет обновлять уведомление по id и держать его без таймаута;
  -- без него (голый vim.notify) крутилка насыпала бы по сообщению на кадр
  local notifier = _G.Snacks and Snacks.notifier
  if not notifier then
    M.notify(msg, nil, title)
    return function() end, update
  end
  progress_seq = progress_seq + 1
  local id = "sqlprogress" .. progress_seq
  local timer, frame = vim.uv.new_timer(), 0
  local function draw()
    -- кадр мог встать в очередь до stop(): он нарисовал бы уже спрятанное уведомление
    -- заново, и крутилка осталась бы висеть
    if not timer then
      return
    end
    frame = frame % #SPINNER + 1
    notifier.notify(msg, vim.log.levels.INFO, {
      id = id,
      title = title or "SQL",
      icon = SPINNER[frame],
      timeout = false,
      history = false, -- в истории уведомлений от крутилки толку нет
    })
  end
  draw()
  timer:start(100, 100, vim.schedule_wrap(draw))
  local function stop()
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    notifier.hide(id)
  end
  return stop, update
end

---multicursor выполняет клавишу на основном курсоре и повторяет на каждом остальном —
---это был бы sqlcmd, а то и выкладка, на курсор. Повтор от самого нажатия плагин не
---даёт отличить, поэтому не выполняется ни один вызов. Смотрим package.loaded, а не
---require: тянуть плагин сюда ради проверки незачем.
---@return boolean
function M.many_cursors(title)
  local mc = package.loaded["multicursor-nvim"]
  if not (mc and mc.hasCursors()) then
    return false
  end
  -- id постоянный: повторы заменяют уведомление, а не складываются в стопку
  M.notify(
    "несколько курсоров — команда не выполнена, <Esc> оставит один",
    vim.log.levels.WARN,
    title,
    "sql_many_cursors"
  )
  return true
end

---UTF-16 с BOM — в utf-8: иначе в сырых байтах не найти ни заголовков секций, ни базы.
---FF FE 00 00 — это UTF-32, не он. Именно vim.iconv: vim.fn.iconv обрывается на NUL.
local function from_utf16(text)
  local bom = text:sub(1, 2)
  local encoding
  if bom == "\255\254" and text:sub(3, 4) ~= "\0\0" then
    encoding = "utf-16le"
  elseif bom == "\254\255" then
    encoding = "utf-16be"
  end
  return encoding and vim.iconv(text:sub(3), encoding, "utf-8") or text
end

function M.read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return ""
  end
  local text = f:read("*a") or ""
  f:close()
  return from_utf16(text)
end

---Буфер файла по пути. Не bufnr(): тот понимает имя как шаблон, а в путях и именах
---подключений бывают его спецсимволы, и на коротком пути он нашёл бы не тот буфер.
---loaded — только загруженный: незагруженный с тем же путём поиск не обрывает.
---@param opts? { loaded: boolean? }
---@return integer?
function M.find_buf(path, opts)
  local want = vim.fs.normalize(path):lower()
  local loaded = opts and opts.loaded
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if
      (not loaded or vim.api.nvim_buf_is_loaded(buf))
      and vim.fs.normalize(vim.api.nvim_buf_get_name(buf)):lower() == want
    then
      return buf
    end
  end
end

---Строка без BOM в начале — без всех, сколько их есть: nvim снимает у файла только
---первый, второй остаётся в буфере текстом, а у прочитанного с диска на месте оба. Бывают
---они и ниже первой строки: у склеенных файлов — в середине.
---Циклом, а не классом [\239\187\191]+: тот съел бы и байты чужого символа.
---@return string
function M.strip_bom(line)
  while line:sub(1, 3) == "\239\187\191" do
    line = line:sub(4)
  end
  return line
end

---Длина правильной UTF-8 последовательности с байта i; nil — байт из неё выбивается.
local function utf8_len(s, i)
  local c = s:byte(i)
  local len
  if c < 0x80 then
    return 1
  elseif c >= 0xC2 and c <= 0xDF then
    len = 2
  elseif c >= 0xE0 and c <= 0xEF then
    len = 3
  elseif c >= 0xF0 and c <= 0xF4 then
    len = 4
  else
    return nil
  end
  for j = 1, len - 1 do
    local cc = s:byte(i + j)
    if not cc or cc < 0x80 or cc > 0xBF then
      return nil
    end
  end
  return len
end

---Строгая проверка UTF-8: отличает utf-8 от cp1251 — и в выводе sqlcmd, и в файле,
---который выкладывают (mssql.deploy).
function M.is_utf8(s)
  local i, n = 1, #s
  while i <= n do
    local len = utf8_len(s, i)
    if not len then
      return false
    end
    i = i + len
  end
  return true
end

---@return integer good правильные многобайтовые последовательности
---@return integer bad выбившиеся байты
---@return string fixed текст с U+FFFD на их месте
local function scan_utf8(s)
  local out, good, bad, i = {}, 0, 0, 1
  while i <= #s do
    local len = utf8_len(s, i)
    if len then
      good = good + (len > 1 and 1 or 0)
      out[#out + 1] = s:sub(i, i + len - 1)
    else
      bad = bad + 1
      out[#out + 1] = "\239\191\189" -- U+FFFD
    end
    i = i + (len or 1)
  end
  return good, bad, table.concat(out)
end

local function from_cp1251(text)
  return (vim.fn.iconv(text, "cp1251", "utf-8"))
end

---Вывод sqlcmd. С -f i:65001 он в utf-8, но когда процессу не досталось консоли — а из
---nvim не достаётся — sqlcmd игнорирует флаг и пишет в ANSI-кодировке. Смотрим байты.
---Один битый байт не должен превращать всю кириллицу ответа в кашу, поэтому сначала
---решаем по тексту целиком, что это: повреждённый utf-8 или cp1251. Сразу по строкам
---нельзя: в cp1251 «Ні» — это байты CD B3, они же правильная пара utf-8.
function M.output_to_utf8(text)
  if M.is_utf8(text) then
    return text
  end
  local good, bad = scan_utf8(text)
  if good <= bad then
    return from_cp1251(text)
  end
  return (
    text:gsub("[^\n]+", function(line)
      local g, b, fixed = scan_utf8(line)
      -- stderr бывает в другой кодировке, чем stdout
      if b >= 2 and b > g then
        return from_cp1251(line)
      end
      return fixed
    end)
  )
end

---Подключения: g:dbs (config.sqldbs) и DB_UI_* из .env рядом с файлом — те же, что
---видит dadbod-ui.
function M.connections(file)
  require("lazy").load({ plugins = { "vim-dotenv", "vim-dadbod" } })
  local env = {}
  local dir = file ~= "" and vim.fs.dirname(file) or vim.uv.cwd()
  local found = vim.fs.find(".env", { path = dir, upward = true, type = "file" })[1]
  if found then
    env = vim.fn.DotenvRead(found)
  elseif vim.fn.exists("*DotenvGet") == 1 then
    env = vim.fn.DotenvGet()
  end
  local prefix = vim.g.db_ui_dotenv_variable_prefix or "DB_UI_"
  local list, seen = {}, {}
  -- g:dbs первым и главнее: одноимённое подключение из старого .env проекта не
  -- задваивает список и не подменяет URL из конфига
  for _, db in ipairs(type(vim.g.dbs) == "table" and vim.g.dbs or {}) do
    list[#list + 1] = { name = db.name, url = db.url }
    seen[db.name:lower()] = true
  end
  for name, url in pairs(env) do
    local short = name:match("^" .. prefix .. "(.+)$")
    if short and not seen[short:lower()] then
      list[#list + 1] = { name = short:lower(), url = url }
    end
  end
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  return list
end

---Хост и база из URL подключения ("" — если их там нет).
function M.url_parts(url)
  local ok, u = pcall(function()
    return vim.fn["db#url#parse"](vim.fn["db#resolve"](url))
  end)
  if not ok then
    return "", ""
  end
  return u.host or "", ((u.path or ""):gsub("^/", ""))
end

---Хост подключения: по нему подключение из .env сверяют с сервером окружения.
function M.host(conn)
  return (M.url_parts(conn.url))
end

---База из URL подключения ("" — если её там нет).
function M.url_db(conn)
  return select(2, M.url_parts(conn.url))
end

---URL подключения с подменённой базой — для b:db, чтобы работало дополнение имён
---таблиц и колонок (vim-dadbod-completion смотрит именно на b:db).
function M.with_database(url, database)
  local base, params = url:match("^([^?]*)(.*)$")
  local authority = base:match("^(.-://[^/]*)")
  if not authority then
    return url
  end
  return authority .. "/" .. database .. params
end

---Подключение по имени из аргумента команды. Регистр не важен с обеих сторон:
---имена из .env приведены к нижнему, а из vim.g.dbs — какие записали.
function M.by_name(list, wanted)
  for _, c in ipairs(list) do
    if c.name:lower() == wanted:lower() then
      return c
    end
  end
end

---Чьи подключения (префикс имени до `_`) скорее нужны для файла: репозиторий esql —
---esql_*, файл под Crocus/ или ServiceControle/ (обе базы на crocus) — crocus_*,
---остальное — dgsql_*. Без файла (буфер запроса) — по текущему каталогу.
function M.preferred_group(file)
  local path = vim.fs.normalize(file ~= "" and file or vim.uv.cwd()):lower()
  local root = vim.fs.root(path, ".git")
  if root and vim.fs.basename(root):lower() == "esql" then
    return "esql"
  end
  for _, dir in ipairs({ "/crocus/", "/servicecontrole/" }) do
    if (path .. "/"):find(dir, 1, true) then
      return "crocus"
    end
  end
  return "dgsql"
end

---Спросить подключение у пользователя. Первыми — подключения группы, которая скорее
---нужна для file (M.preferred_group), дальше в прежнем порядке: список из g:dbs один на
---все проекты, и без этого из esql первым стоял бы dgsql_dev.
function M.select(list, prompt, cb, file)
  local group = M.preferred_group(file or "")
  local rank = {}
  for i, c in ipairs(list) do
    rank[c] = (c.name:lower():match("^[^_]+") == group and 0 or #list) + i
  end
  list = vim.list_slice(list)
  table.sort(list, function(a, b)
    return rank[a] < rank[b]
  end)
  vim.ui.select(list, {
    prompt = prompt,
    format_item = function(c)
      return c.name
    end,
  }, cb)
end

---Аргументы аутентификации sqlcmd и окружение с паролем.
---@return string[] args, table<string, string> env
---@return string? why запускать sqlcmd нельзя, и почему
function M.auth_args(url)
  local u = vim.fn["db#url#parse"](vim.fn["db#resolve"](url))
  local params = u.params or {}
  -- port разбор отдаёт отдельно от host; sqlcmd ждёт «host,port»
  local server = u.port and u.port ~= "" and (u.host .. "," .. u.port) or u.host
  local args = { "-S", server }
  if u.user and u.user ~= "" then
    vim.list_extend(args, { "-U", u.user })
  else
    table.insert(args, "-E") -- доменная учётка
  end
  local trust = params.trustServerCertificate or params.TrustServerCertificate
  if trust and tostring(trust):match("^[1tTyY]") then
    table.insert(args, "-C")
  end
  local env, why = {}, nil
  if u.password and u.password ~= "" then
    env.SQLCMDPASSWORD = u.password -- через окружение, а не -P, чтобы не светить в списке процессов
  elseif u.user and u.user ~= "" then
    -- без своего пароля sqlcmd взял бы SQLCMDPASSWORD другой учётки или пошёл с пустым,
    -- а несколько неудачных входов подряд блокируют учётку
    why =
      "нет пароля: сразу после старта nvim он ещё читается — повторите через пару секунд"
  end
  return args, env, why
end

---Путь для sqlcmd: путь с прямыми слэшами он обрезает на первом двоеточии
---("file C: Access is denied"), поэтому на Windows отдаём его в родном виде.
function M.native_path(path)
  local p = vim.fs.normalize(path)
  return vim.fn.has("win32") == 1 and (p:gsub("/", [[\]])) or p
end

---Флаги sqlcmd в одном месте: набор неочевидный, а собирался он раньше в шести
---местах по-разному.
---  -b         ненулевой код возврата при ошибке, иначе её не отличить от успеха
---  -I         QUOTED_IDENTIFIER ON — скриптам на входе он нужен всегда
---  -r         ошибки в stderr: без этого их не видно в выводе деплоя
---  -f i:<cp>  кодировка входа. Форма именно i:<cp>: от неё sqlcmd пишет вывод в
---             utf-8, а от голого -f <cp> — в ANSI-кодировке консоли. Добавлять
---             o:65001 нельзя: вместе с -r эта пара переключает весь вывод обратно
---             в ANSI (sqlcmd 15.0.4298.1)
---  -w         ширина строки: без неё sqlcmd ломает её на 80 символах и таблица
---             едет в кашу
---  -y/-Y      до скольких символов резать колонки. -y0 значит «не резать», а для
---             -Y ноль не документирован — в этом случае его не ставим
---@param o { query: string?, input: string?, codepage: string?, width: integer?, trunc: integer?, stderr: boolean? }
function M.args(o)
  local a = { "-b", "-f", o.codepage or "i:65001" }
  if o.input then
    table.insert(a, "-I")
  end
  if o.stderr then
    table.insert(a, "-r")
  end
  if o.width then
    vim.list_extend(a, { "-w", tostring(o.width) })
  end
  if o.trunc then
    vim.list_extend(a, { "-y", tostring(o.trunc) })
    if o.trunc > 0 then
      vim.list_extend(a, { "-Y", tostring(o.trunc) })
    end
  end
  if o.query then
    vim.list_extend(a, { "-Q", o.query })
  end
  if o.input then
    vim.list_extend(a, { "-i", M.native_path(o.input) })
  end
  return a
end

---Есть ли sqlcmd вообще. Проверка тут, а не в каждой команде: без неё вызов просто
---молча ничего не делает.
function M.ensure(title)
  if vim.fn.executable("sqlcmd") == 1 then
    return true
  end
  M.notify("sqlcmd не найден в PATH", vim.log.levels.ERROR, title)
  return false
end

---Запущенные прямо сейчас sqlcmd. Общий список, а не хэндл у того, кто запускал:
---запрос асинхронный, и отменяют его обычно уже из другого окна.
local jobs = {}

---Отменить всё, что сейчас выполняется: убиваем сам sqlcmd, а сервер, заметив
---оборванное соединение, гасит и сам запрос.
---@return string[] какие подключения/базы были остановлены
function M.cancel()
  local stopped = {}
  for job in pairs(jobs) do
    job.cancelled = true -- колбэк всё равно придёт, и по флагу видно, что ответа в нём нет
    pcall(function()
      job.proc:kill("sigterm") -- на Windows libuv всё равно завершает процесс принудительно
    end)
    stopped[#stopped + 1] = job.label
  end
  return stopped
end

---sqlcmd на подключении conn в базе database с аргументами extra.
---@param on_done fun(code: integer, text: string, cancelled: boolean) вызывается вне основного цикла
---@return table? процесс; nil — запустить не удалось (уведомление уже показано), колбэка
---не будет
function M.sqlcmd(conn, database, extra, on_done)
  if not M.ensure() then
    return nil
  end
  local job = { label = conn.name .. "/" .. database }
  -- vim.system бросает исключение, если запускать нечего, а разбор URL — на кривом URL;
  -- без pcall вызывающий не дошёл бы до остановки крутилки
  local why
  local ok = pcall(function()
    local args, env, refusal = M.auth_args(conn.url)
    if refusal then
      why = refusal
      return
    end
    local cmd = vim.list_extend({ "sqlcmd" }, args)
    vim.list_extend(cmd, { "-d", database })
    vim.list_extend(cmd, extra)
    job.proc = vim.system(cmd, { env = env }, function(res)
      jobs[job] = nil
      on_done(
        res.code,
        (M.output_to_utf8((res.stdout or "") .. (res.stderr or "")):gsub("\r", "")),
        job.cancelled == true
      )
    end)
  end)
  if why then
    M.notify(why, vim.log.levels.ERROR)
    return nil
  end
  if not ok then
    -- текст ошибки не показываем: в нём может оказаться URL или аргументы с учёткой
    M.notify("sqlcmd не запустился: " .. job.label, vim.log.levels.ERROR)
    return nil
  end
  jobs[job] = true
  return job.proc
end

---sqlcmd вместе с тем, что раньше повторяла каждая команда с окном ответа: запрос через
---временный файл, крутилка, отмена. Выкладка сюда не ходит: у неё отмена значит
---«показать то, что успело выложиться», а здесь — «ответа нет».
---@param o table
---  conn, db — куда
---  opts     — флаги для M.args
---  lines    — текст запроса: уйдёт через временный файл (-i), а не -Q — командная
---             строка приезжает в sqlcmd в ANSI и кириллица в литералах бьётся, а файл
---             с -f i:65001 читается как utf-8
---  progress — текст крутилки на время запроса (nil — без неё)
---  title    — её заголовок
---@param cb fun(code: integer, text: string) в основном цикле; после :SqlCancel не зовётся —
---sqlcmd отдаёт обрывок вывода или пустоту, а окно с ответом ещё и затёрло бы прошлый,
---настоящий результат
function M.run(o, cb)
  local opts, input = o.opts or {}, nil
  if o.lines then
    input = vim.fn.tempname() .. ".sql"
    vim.fn.writefile(o.lines, input)
    opts = vim.tbl_extend("force", opts, { input = input })
  end
  local done = o.progress and M.progress(o.progress, o.title) or function() end
  local function cleanup()
    done()
    if input then
      os.remove(input)
    end
  end
  local started = M.sqlcmd(o.conn, o.db, M.args(opts), function(code, text, cancelled)
    vim.schedule(function()
      cleanup()
      if not cancelled then
        cb(code, text)
      end
    end)
  end)
  if not started then
    cleanup() -- процесс не запустился, колбэка не будет — гасим сами
  end
end

---Первая строка вывода sqlcmd, по которой понятно, что случилось: шапка «Msg N, Level …»
---без самого текста ничего не говорит.
local function first_error(text)
  for line in text:gmatch("[^\r\n]+") do
    line = vim.trim(line)
    if line ~= "" and not line:match("rows affected") and not line:match("^Msg %d+,") then
      return line
    end
  end
end

---Корутины M.async: внутри них M.query не стоит в ожидании, а отдаёт управление.
local async = setmetatable({}, { __mode = "k" })

local function resume(co, ...)
  local ok, err = coroutine.resume(co, ...)
  if not ok then
    error(debug.traceback(co, tostring(err)), 0)
  end
end

---Выполнить fn так, чтобы запросы внутри неё не подвешивали nvim: M.query отдаёт
---управление и продолжает fn в основном цикле, когда придёт ответ. fn сама проверяет,
---что после ответа её результат ещё нужен.
function M.async(fn)
  local co = coroutine.create(fn)
  async[co] = true
  resume(co)
end

---Разовый запрос одной колонки через sqlcmd (ответ короткий и быстрый): синхронный, а
---внутри M.async — без подвисания.
---@return string[] rows
---@return string? err запрос не выполнен; пустой rows без err — сервер ответил «ничего нет»
function M.query(conn, database, sql)
  if vim.fn.executable("sqlcmd") ~= 1 then
    return {}, "sqlcmd не найден в PATH"
  end
  local parsed, args, env, why = pcall(M.auth_args, conn.url)
  if not parsed then
    return {}, "не разобрался URL подключения" -- сам текст ошибки может содержать учётку
  end
  if why then
    return {}, why
  end
  local cmd = vim.list_extend({ "sqlcmd" }, args)
  vim.list_extend(cmd, { "-d", database })
  -- -h-1 -W: без заголовка и без выравнивания пробелами, -l 10: не ждать минуту,
  -- если сервера нет на месте
  vim.list_extend(cmd, M.args({ query = "SET NOCOUNT ON; " .. sql }))
  vim.list_extend(cmd, { "-l", "10", "-h-1", "-W" })
  local co = coroutine.running()
  local yields = co and async[co]
  -- пока query ждёт синхронно, команду не ввести, так что отменяют только асинхронные
  local job = yields and { label = conn.name .. "/" .. database .. " (служебный запрос)" }
  local ok, res = pcall(function()
    if not yields then
      return vim.system(cmd, { env = env }):wait()
    end
    job.proc = vim.system(cmd, { env = env }, function(out)
      jobs[job] = nil
      vim.schedule(function()
        resume(co, out)
      end)
    end)
    jobs[job] = true
  end)
  if not ok then
    local code = tostring(res):match("%f[%w]E%u+")
    return {}, "sqlcmd не запустился" .. (code and (" (" .. code .. ")") or "")
  end
  if yields then
    res = coroutine.yield()
    if job.cancelled then
      return {}, "запрос отменён"
    end
  end
  if res.code ~= 0 then
    local text = M.output_to_utf8((res.stdout or "") .. (res.stderr or ""))
    return {}, first_error(text) or ("sqlcmd вернул " .. res.code)
  end
  local rows = {}
  for line in M.output_to_utf8(res.stdout or ""):gmatch("[^\r\n]+") do
    if not line:match("rows affected") then
      rows[#rows + 1] = line
    end
  end
  return rows
end

---:SqlCancel — команда общая на все: отменяют не «деплой» или «запрос», а то, что
---сейчас крутится, а знает об этом только список jobs.
function M.setup()
  vim.keymap.set(
    "n",
    "<leader>dc",
    "<cmd>SqlCancel<cr>",
    { desc = "Отменить выполняющийся sqlcmd" }
  )
  vim.api.nvim_create_user_command("SqlCancel", function()
    local stopped = M.cancel()
    if #stopped == 0 then
      M.notify("нечего отменять", vim.log.levels.WARN)
    else
      M.notify("отменено: " .. table.concat(stopped, ", "), vim.log.levels.WARN)
    end
  end, { desc = "Прервать выполняющиеся sqlcmd (:SqlRun, :SqlDeploy)" })
end

return M
