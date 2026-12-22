-- Куда идти для текущего файла: какое подключение и какие базы.
--
-- Сервер и базы — по правилам репозитория из .claude/repo-conventions.json, тем же, по
-- которым выкладывает скилл deploy-commit (x:/Git/Dev/ClaudeSkillsMarketplace):
--   сервер — environment верхней папки пути (Crocus -> crocus), иначе environment
--            своего правила PATH_RULES (ServiceControle -> crocus), иначе
--            defaultServerEnvironment; адрес из .mcp.environments.json, а
--            логин/пароль — из подключения DB_UI_* с таким же хостом;
--   базы   — из «сторожа» самого файла, если он там есть (usBases ... OptionsDB & маска
--            рядом с DROP — так объект сам говорит, в каких базах он должен жить;
--            маска часто даёт несколько баз: 0x3000000 -> datagroup + ics_ua97),
--            иначе по пути внутри репозитория — см. PATH_RULES ниже; в Alter/** —
--            только по первой строке файла («-- buh»), см. ALTER_BASES.
-- Реестр usBases читается с того сервера, куда едет файл: у каждого сервера он свой
-- (на crocus — Crocus/icsMaster/icsFiles), и сторож при выкладке смотрит именно в него.
--
-- Без repo-conventions.json (обычный репозиторий) работают запасные правила:
-- dev-подключение по имени/хосту и база из первой папки пути либо из URL.
--
-- Важнее всех правил — цель, записанная в самом файле первой строкой
-- `-- sqlquery: conn/db` (как у постоянного запроса, mssql.query; ставится через
-- <leader>ds). Это для разовых скриптов в своей папке вне репозитория: правилам там
-- зацепиться не за что, dev-подключений несколько, и каждый <leader>dd спрашивал
-- подключение заново, а базу брал из URL.

local sql = require("mssql.conn")

local M = {}

local db_cache = {}

---Сколько миллисекунд помнить, что сервер не ответил: одна команда спрашивает его на
---каждом правиле, и без этого ждала бы тайм-аут каждый раз. В кэш ответов ошибка не
---попадает — вернувшийся сервер не требует :SqlCacheClear.
M.failure_ttl = 5000
local failures = {}

---Ответ из кэша или от load(); load возвращает value, err.
local function cached(cache, key, load)
  if cache[key] then
    return cache[key]
  end
  local failed = failures[key]
  if failed and vim.uv.hrtime() < failed.expires then
    return nil, failed.err
  end
  local value, err = load()
  if err then
    failures[key] = { err = err, expires = vim.uv.hrtime() + M.failure_ttl * 1e6 }
    return nil, err
  end
  cache[key] = value
  return value
end

local function unanswered(conn, err)
  return ("%s не ответил: %s"):format(conn.name, err)
end

---Список баз на сервере — чтобы не гадать, база ли первая папка пути.
---@return table<string, string>? names nil — сервер не ответил
---@return string? err
local function server_databases(conn)
  return cached(db_cache, conn.url, function()
    local lines, err = sql.query(conn, "master", "SELECT name FROM sys.databases")
    local names = {}
    for _, line in ipairs(lines) do
      names[line:lower()] = line
    end
    return names, err
  end)
end

---Базы сервера подключения по алфавиту — для выбора базы руками (:SqlConn).
---@return string[]? names
---@return string? err готовое сообщение, почему списка нет
function M.databases(conn)
  local names, err = server_databases(conn)
  if not names then
    return nil, unanswered(conn, err)
  end
  local out = vim.tbl_values(names)
  table.sort(out, function(a, b)
    return a:lower() < b:lower()
  end)
  return out
end

local pending = {}

---Базы сервера только из кэша — для дополнения в командной строке: blink зовёт его на
---каждую букву, и молчащий сервер подвешивал бы набор. Нет в кэше — спросить в фоне и
---пока вернуть пусто: имена появятся со следующей буквы.
---@return string[]
function M.cached_databases(conn)
  if db_cache[conn.url] then
    return M.databases(conn)
  end
  if not pending[conn.url] then
    pending[conn.url] = true
    sql.async(function()
      server_databases(conn)
      pending[conn.url] = nil
    end)
  end
  return {}
end

---Путь файла внутри репозитория (в нижнем регистре, через /) и корень репозитория.
local function repo_path(file)
  local root = file ~= "" and vim.fs.root(file, ".git") or nil
  if not root then
    return nil, nil
  end
  root = vim.fs.normalize(root)
  return vim.fs.normalize(file):sub(#root + 2):lower(), root
end

---Первая папка пути внутри репозитория, имя репозитория и его корень.
local function repo_folder(file)
  local rel, root = repo_path(file)
  if not rel then
    return nil, nil, nil
  end
  return rel:match("^([^/]+)/"), vim.fs.basename(root), root
end

---Строка цели в начале файла; та же, что у постоянного запроса (mssql.query).
M.HEADER = "^%-%-%s*sqlquery:%s*([^/%s]+)/(%S+)"

---Первая строка файла: из открытого буфера, если он есть, — строку могли вписать
---(или поменять через <leader>ds) и ещё не сохранить, а K и статус смотрят сразу.
local function first_line(file)
  local buf = sql.find_buf(file, { loaded = true })
  if buf then
    return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  end
  return sql.read_file(file):match("^[^\r\n]*")
end

---Цель, записанная в файле первой строкой `-- sqlquery: conn/db`.
---@return { conn: string, db: string }?
function M.pinned(file)
  if not file or file == "" then
    return nil
  end
  local conn, db = sql.strip_bom(first_line(file)):match(M.HEADER)
  if conn then
    return { conn = conn, db = db }
  end
end

local json_cache = {}

local function read_json(path)
  if json_cache[path] == nil then
    local ok, data = pcall(vim.json.decode, sql.read_file(path))
    json_cache[path] = ok and data or false
  end
  return json_cache[path] or nil
end

---.claude/repo-conventions.json — правила репозитория, по которым выкладывает и скилл
---deploy-commit: маска OptionsDB и сервер (environment) для верхней папки пути.
local function conventions(root)
  return root and read_json(root .. "/.claude/repo-conventions.json") or nil
end

---Правила верхней папки пути из repo-conventions.json. Из них нужен только
---environment (Crocus -> crocus): базы выбираются по сторожу и PATH_RULES.
local function folder_rules(conv, folder)
  local masks = conv.usBases and conv.usBases.topFolderMasks
  if not (masks and folder) then
    return nil
  end
  if masks[folder] then
    return masks[folder]
  end
  for name, rules in pairs(masks) do
    if name:lower() == folder:lower() then
      return rules
    end
  end
end

---Окружения репозитория (имя -> адрес сервера) из его .mcp.environments.json.
local function environments(root, conv)
  local data = read_json(root .. "/" .. (conv.mcpEnvironmentsPath or ".claude/.mcp.environments.json"))
  -- адрес там — ${secret:MSSQL_SERVER_*}, как его раскрывает сам mssql-mcp-server
  for _, e in ipairs(data and data.environments or {}) do
    e.server = e.server
      and e.server:gsub("%${secret:([%w_]+)}", function(name)
        return os.getenv(name) or ""
      end)
  end
  return data and data.environments or {}
end

---Адрес сервера по имени окружения.
local function env_server(root, conv, name)
  for _, e in ipairs(environments(root, conv)) do
    if e.name == name then
      return e.server
    end
  end
end

---Подключение с таким же хостом: сервер знает .mcp.environments.json, а логин и
---пароль — только .env (в environments-файле вместо пароля ${secret:...}).
local function connection_for_server(list, server)
  if not server or server == "" then
    return nil
  end
  for _, c in ipairs(list) do
    if sql.host(c):lower() == server:lower() then
      return c
    end
  end
end

-- Что считается «сторожем»: только самоудаление объекта —
--   if not exists (select 1 from icsMaster.dbo.usBases
--                   where dbName = DB_NAME() and OptionsDB & 0x1000000 <> 0)
--   begin DROP PROC dbo.SomeProc end
-- Такую маску объект сам называет своим ответом на вопрос «в каких базах я живу».
-- В _FK/_TAB/_TRG та же конструкция значит совсем другое — условное содержимое
-- («в этих базах ещё и создать индекс/констрейнт», а с not exists — «во всех, кроме
-- этих»), и маской считать её нельзя: для таких файлов работают правила по пути.
local DROP_KINDS = { "proc", "procedure", "view", "function", "func", "trigger", "table" }

local function drops_object(chunk)
  for _, kind in ipairs(DROP_KINDS) do
    if chunk:find("drop%s+" .. kind .. "%f[%A]") then
      return true
    end
  end
  return false
end

-- Маску пишут и шестнадцатеричной, и десятичной, а два условия — в любом порядке.
local DBNAME = "dbname%s*=%s*db_name%(%)"
local OPTIONS = "optionsdb%s*&%s*(%w+)"
local GUARDS = {
  "()usbases%s+where%s+" .. DBNAME .. "%s+and%s+" .. OPTIONS,
  "()usbases%s+where%s+" .. OPTIONS .. "%s*<>%s*0%s+and%s+" .. DBNAME,
}

---Есть ли в тексте самоудаление по usBases ... OptionsDB, в каком бы виде условие ни
---было записано.
local function looks_guarded(text)
  for _, head in ipairs({ "if%s+exists%s*()", "if%s+not%s+exists%s*()" }) do
    for pos in text:gmatch(head) do
      local cond = text:match("^%b()", pos)
      if
        cond
        and cond:find("usbases", 1, true)
        and cond:find("optionsdb", 1, true)
        and drops_object(text:sub(pos + #cond, pos + #cond + 400))
      then
        return true
      end
    end
  end
  return false
end

---Маска OptionsDB из сторожа файла. Масок бывает несколько (в файле несколько
---объектов) — берём первую, как это делает скилл deploy-commit.
---@return string? mask
---@return boolean? unparsed сторож, похоже, есть, а маску из него взять не вышло
local function guard_mask(file)
  local text = sql.read_file(file):lower()
  local first, found
  for _, guard in ipairs(GUARDS) do
    for pos, mask in text:gmatch(guard) do
      local before = text:sub(math.max(1, pos - 80), pos - 1)
      if
        (mask:match("^0x%x+$") or mask:match("^%d+$"))
        and before:match("if%s+not%s+exists%s*%(%s*select[^()]*$")
        and drops_object(text:sub(pos, pos + 400))
      then
        if not first or pos < first then
          first, found = pos, mask
        end
        break
      end
    end
  end
  if found then
    return found
  end
  return nil, looks_guarded(text)
end

local mask_cache = {}

---Базы по маске из реестра usBases (icsMaster) сервера registry.
---@return string[]? names nil — сервер не ответил
---@return string? err
local function mask_databases(mask, registry)
  return cached(mask_cache, registry.url .. " " .. mask, function()
    local names, err =
      sql.query(registry, "icsMaster", "select dbName from dbo.usBases where OptionsDB & " .. mask .. " <> 0")
    return names, err
  end)
end

-- Куда выкладывать по пути внутри репозитория — первое подходящее правило.
-- Порядок важен: ics_ua97/bk/ и ics_ua97/Support/ должны стоять раньше ics_ua97/.
-- В databases перечислены варианты одной и той же базы для разных репозиториев:
-- берётся тот, который есть на целевом сервере (bk — это datagroup в dgsql и
-- icsZao в esql; серверы у них разные, так что двусмысленности нет).
-- Префиксы — в нижнем регистре: repo_path приводит к нему путь, и «Files/» не совпал
-- бы ни с чем. Имена баз — как угодно, их сверяют без учёта регистра.
-- environment — сервер для папки, которой нет в topFolderMasks repo-conventions.json
-- (там только Crocus и icsMaster): иначе файл ушёл бы на defaultServerEnvironment, где
-- его базы нет. Работает, только если такое окружение есть в .mcp.environments.json
-- репозитория, — в esql crocus нет, и там остаётся честное «базы нет».
local PATH_RULES = {
  { prefix = "crocus/", databases = { "Crocus" } },
  { prefix = "bk/", databases = { "datagroup", "icsZao" } },
  { prefix = "ics_ua97/bk/", databases = { "datagroup", "icsZao" } },
  { prefix = "ics_ua97/support/", databases = { "DEV_NEW" } },
  -- лежат в ics_ua97, но это объекты datagroup; без правила файл без сторожа ушёл бы в ics_ua97
  { prefix = "ics_ua97/idf/", databases = { "datagroup" } },
  { prefix = "ics_ua97/billinginbuh/", databases = { "datagroup" } },
  { prefix = "ics_ua97/sap/", databases = { "datagroup" } },
  { prefix = "ics_ua97/", databases = { "ics_ua97" } },
  { prefix = "icsmaster/", databases = { "icsMaster" } },
  -- модуль Crocus (cc*): база ServiceControle есть только на crocus-сервере
  { prefix = "servicecontrole/", databases = { "ServiceControle" }, environment = "crocus" },
  -- веб-сервис биллинга: верхняя папка DataGroupWebService в topFolderMasks не попадает,
  -- и без своего environment файл уезжал на default, где базы Crocus нет
  { prefix = "datagroupwebservice/crocus/", databases = { "Crocus" }, environment = "crocus" },
  { prefix = "files/", databases = { "icsFiles" } },
}

---Первое подходящее файлу правило PATH_RULES.
local function path_rule(file)
  local rel = repo_path(file)
  if not rel then
    return nil
  end
  for _, rule in ipairs(PATH_RULES) do
    if rel:sub(1, #rule.prefix) == rule.prefix then
      return rule
    end
  end
end

---База по правилам PATH_RULES.
---@return string|false|nil database nil — правило не подошло, решают следующие;
---false — правило подошло, но нужной базы на сервере нет. Дальше гадать нельзя:
---запасное правило увело бы файл в базу из URL, то есть выложило бы не туда
---@return string? how
---@return boolean? failed false из-за того, что сервер не ответил
local function database_by_rules(file, conn)
  local rule = path_rule(file)
  if not rule then
    return nil
  end
  local names, err = server_databases(conn)
  if not names then
    return false, unanswered(conn, err), true
  end
  for _, name in ipairs(rule.databases) do
    local exact = names[name:lower()]
    if exact then
      return exact, "по пути " .. rule.prefix .. "**"
    end
  end
  return false,
    ("для %s** нужна база %s, а на %s её нет"):format(
      rule.prefix,
      table.concat(rule.databases, " или "),
      conn.name
    )
end

-- Alter/** — разовые скрипты, а не объекты: ни сторожа, ни папки базы у них нет, база
-- записана первой строкой, комментарием: «-- buh», «--ua», «-- icsMaster». Имён может
-- быть несколько через запятую — выкладывается во все. Как и в PATH_RULES, databases —
-- варианты одной базы для разных репозиториев (buh — datagroup в dgsql, icsZao в esql).
local ALTER_BASES = {
  ua = { databases = { "ics_ua97" } },
  ics_ua97 = { databases = { "ics_ua97" } },
  master = { databases = { "icsMaster" } },
  icsmaster = { databases = { "icsMaster" } },
  buh = { databases = { "datagroup", "icsZao" } },
  datagroup = { databases = { "datagroup", "icsZao" } },
  icszao = { databases = { "datagroup", "icsZao" } },
  crocus = { databases = { "Crocus" }, environment = "crocus" },
  dev = { databases = { "DEV_NEW" } },
  dev_new = { databases = { "DEV_NEW" } },
  dup_old_data = { databases = { "DUP_Old_Data" } },
}

local ALTER_HINT =
  "первой строкой Alter-файла должна быть база: -- ua / master / buh / crocus / dev / DUP_Old_Data"

---Базы из первой строки файла в Alter/**.
---Незнакомое имя — отказ целиком, а не «выложить в те, что узнали»: разовый скрипт,
---выкладка которого пропустила базу, найдётся не скоро. Отказ же и тогда, когда первая
---строка — закомментированный код («--select * from …»): это тоже не база.
---@return { header: string, groups: { databases: string[] }[], environment: string? }|false|nil rule
---nil — файл не из Alter/**; false — из Alter/**, но базы в первой строке нет
---@return string? why
local function alter_rule(file)
  local rel = repo_path(file)
  if not (rel and rel:match("^alter/")) then
    return nil
  end
  local text = sql.strip_bom(sql.read_file(file))
  local line = text:match("^[^\r\n]*")
  -- строку цели <leader>ds вставляет над базой; сюда доходит только чужое подключение,
  -- а для него этой строки как будто нет
  if line:match(M.HEADER) then
    line = sql.strip_bom(text:match("^[^\n]*\n([^\r\n]*)") or "")
  end
  local names = line:match("^%s*%-%-(.*)$")
  if not names then
    return false, ALTER_HINT
  end
  local rule = { header = vim.trim(line), groups = {} }
  for name in names:gmatch("[^,%s]+") do
    local base = ALTER_BASES[name:lower()]
    if not base then
      return false, ("«%s» — не база; %s"):format(name, ALTER_HINT)
    end
    rule.groups[#rule.groups + 1] = base
    rule.environment = rule.environment or base.environment
  end
  if #rule.groups == 0 then
    return false, ALTER_HINT
  end
  return rule
end

---Базы Alter-файла на этом сервере: для каждого имени — тот вариант, что на нём есть.
---@return string[]|false|nil databases nil — файл не из Alter/**; false — базы нет
---@return string? how
---@return boolean? failed false из-за того, что сервер не ответил
local function database_by_alter(file, conn)
  local rule, why = alter_rule(file)
  if rule == nil then
    return nil
  end
  if not rule then
    return false, why
  end
  local names, err = server_databases(conn)
  if not names then
    return false, unanswered(conn, err), true
  end
  local dbs, seen = {}, {}
  for _, group in ipairs(rule.groups) do
    local exact
    for _, name in ipairs(group.databases) do
      exact = exact or names[name:lower()]
    end
    if not exact then
      return false,
        ("для «%s» нужна база %s, а на %s её нет"):format(
          rule.header,
          table.concat(group.databases, " или "),
          conn.name
        )
    end
    if not seen[exact:lower()] then
      seen[exact:lower()] = true
      dbs[#dbs + 1] = exact
    end
  end
  return dbs, "по первой строке «" .. rule.header .. "»"
end

---Запасное правило: первая папка пути, если такая база есть на сервере, иначе база из URL.
local function database_by_path(file, conn)
  local first = repo_folder(file)
  local url_db = sql.url_db(conn)
  if first then
    local names, err = server_databases(conn)
    if not names then
      return nil, unanswered(conn, err), true
    end
    local exact = names[first:lower()]
    if exact and exact:lower() ~= url_db:lower() then
      return exact, "база из пути"
    end
  end
  if url_db == "" then
    return nil, "в URL подключения нет базы"
  end
  return url_db, "база из URL"
end

---Запасное правило выбора подключения: test-подключения отбрасываются (молча выкладывать
---можно только в dev), среди dev-подключений берётся то, чья база из URL совпадает с первой папкой
---пути, потом — чей сервер единственный, где есть база с таким именем, потом — чьё имя
---содержит имя репозитория.
---@return table? conn nil — выбор неоднозначен, спрашиваем
---@return string? why кто из серверов не ответил: тогда не угадываем
local function connection_by_name(file, list)
  local dev = vim.tbl_filter(function(c)
    return c.name:lower():match("dev$") ~= nil
  end, list)
  local cands = #dev > 0 and dev or list
  if #cands == 1 then
    return cands[1]
  end
  if #dev == 0 then
    return nil -- нет подключений с dev в имени: молча выкладывать некуда
  end
  local first, repo = repo_folder(file)
  if first then
    local hosting, silent = {}, nil
    for _, c in ipairs(dev) do
      if sql.url_db(c):lower() == first:lower() then
        return c
      end
      local names, err = server_databases(c)
      if not names then
        silent = silent or unanswered(c, err)
      elseif names[first:lower()] then
        hosting[#hosting + 1] = c
      end
    end
    if silent then
      return nil, silent
    end
    if #hosting == 1 then
      return hosting[1]
    end
  end
  if repo then
    for _, c in ipairs(dev) do
      if c.name:lower():find(repo:lower(), 1, true) then
        return c
      end
    end
  end
  return nil
end

---Сервер для файла: environment верхней папки, иначе defaultServerEnvironment.
---@return table? conn nil — правил нет и запасные не сработали, спрашиваем
---@return string? why сервер не ответил, и потому не сработали
function M.resolve_connection(file, list)
  local pin = M.pinned(file)
  if pin then
    -- опечатка в имени — спросить, а не молча уйти туда, куда ведут правила
    return sql.by_name(list, pin.conn)
  end
  local first, _, root = repo_folder(file)
  local conv = conventions(root)
  if conv then
    local rules = folder_rules(conv, first)
    local by_path = path_rule(file)
    local alter = alter_rule(file)
    -- по очереди: правило репозитория, первая строка Alter-файла, своё правило по пути,
    -- окружение по умолчанию; окружения из ALTER_BASES/PATH_RULES в этом репозитории
    -- может не быть — тогда дальше
    for _, env in ipairs({
      (rules and rules.environment) or false,
      (alter and alter.environment) or false,
      (by_path and by_path.environment) or false,
      conv.defaultServerEnvironment or false,
    }) do
      local conn = env and connection_for_server(list, env_server(root, conv, env))
      if conn then
        return conn
      end
    end
  end
  return connection_by_name(file, list)
end

---Базы для файла: первая строка Alter-файла, иначе сторож самого файла (он же даёт
---мультидеплой), иначе правило по пути, иначе запасное правило по папке/URL.
---@return string[] databases, string? how откуда они взялись или почему их нет — для сообщения
---@return boolean? failed баз нет, потому что сервер не ответил (how — кто и почему)
function M.resolve_databases(file, conn, list)
  -- строка цели говорит и о базе, но только для своего подключения: выбрали руками
  -- другое (!) — база по правилам, как будто строки нет
  local pin = M.pinned(file)
  if pin and pin.conn:lower() == conn.name:lower() then
    local how = ("по первой строке «-- sqlquery: %s/%s»"):format(pin.conn, pin.db)
    local names, err = server_databases(conn)
    if not names then
      return {}, unanswered(conn, err), true
    end
    local exact = names[pin.db:lower()]
    if not exact then
      return {}, ("%s: базы %s на %s нет"):format(how, pin.db, conn.name)
    end
    return { exact }, how
  end
  -- Alter/** решает только первая строка: без неё — отказ, а не база из URL
  local alter, alter_how, alter_failed = database_by_alter(file, conn)
  if alter ~= nil then
    return alter or {}, alter_how, alter_failed
  end
  local mask, unparsed = guard_mask(file)
  -- базу всё равно выбираем по пути, но молчать нельзя: объект мог жить не только там
  local note = unparsed and ", сторож не разобран" or ""
  if mask then
    -- Реестр — с того сервера, куда едет файл: сторож при выкладке смотрит в icsMaster
    -- своего сервера, а реестры у серверов разные (Crocus 0x8000000 записан только на
    -- crocus). С реестром default файл из ics_ua97/bk с маской 0xB000000 на crocus
    -- не находил Crocus и упирался в правило по пути. Реестр default — только если на
    -- сервере файла icsMaster нет.
    local here, err = server_databases(conn)
    if not here then
      return {}, unanswered(conn, err), true
    end
    local registry = conn
    if not here.icsmaster then
      local _, root = repo_path(file)
      local conv = conventions(root)
      registry = conv and connection_for_server(list, env_server(root, conv, conv.defaultServerEnvironment)) or conn
    end
    -- на сервере могут быть не все базы реестра: оставляем только те, что на нём есть.
    -- Так отсекается чужой сторож, скопированный в Crocus/** из ics_ua97
    -- (0x3000000 -> datagroup + ics_ua97, которых на Crocus нет).
    local listed, registry_err = mask_databases(mask, registry)
    if not listed then
      return {}, unanswered(registry, registry_err), true
    end
    local dbs = {}
    for _, db in ipairs(listed) do
      local exact = here[db:lower()]
      if exact then
        dbs[#dbs + 1] = exact
      end
    end
    if #dbs > 0 then
      return dbs, "usBases " .. mask
    end
    -- маска ничего не дала на этом сервере (в Crocus/** лежат сторожа, скопированные
    -- из ics_ua97) — молча уходим на правило по пути, там оно и должно решать
  end
  local db, how, failed = database_by_rules(file, conn)
  if db == nil then
    db, how, failed = database_by_path(file, conn)
  end
  if failed then
    return {}, how, true
  end
  -- db == false — правило знает, что базы нет: запасное тут только навредило бы
  return db and { db } or {}, how .. note
end

---Подключение и базы по правилам, без вопросов — для тех, кому спрашивать нельзя:
---дополнению (окно выбора посреди набора текста) и выкладке пачкой (по вопросу на файл).
---@param list table[]? подключения; nil — из .env рядом с файлом
---@param conn table? подключение уже выбрано руками — тогда по правилам только базы
---@return { conn: table, dbs: string[], how: string?, list: table[] }? target
---@return string? why почему цели нет — для сообщения
---@return boolean? failed цели нет, потому что сервер не ответил
function M.resolve(file, list, conn)
  list = list or sql.connections(file)
  if #list == 0 then
    return nil, sql.NO_CONNECTIONS
  end
  local why
  if not conn then
    conn, why = M.resolve_connection(file, list)
  end
  if not conn then
    return nil, why or "не определилось подключение", why and true
  end
  local dbs, how, failed = M.resolve_databases(file, conn, list)
  if failed then
    return nil, how, true
  end
  if #dbs == 0 then
    return nil, "не определилась база" .. (how and (" (" .. how .. ")") or "")
  end
  return { conn = conn, dbs = dbs, how = how, list = list }
end

-- Базы, копия которых живёт на каждом сервере репозитория: в dgsql icsMaster есть и на
-- datagroup (default), и на биллинге (crocus), и объект из неё должен появиться на обоих.
-- Сторож и PATH_RULES называют базы, а сервер у файла один, — поэтому отдельно.
local EVERY_SERVER = { icsmaster = true }

---Другие серверы репозитория, куда тоже надо выложить: из баз файла — те, что есть на
---каждом сервере (EVERY_SERVER), если на том сервере такая база есть. Только для
---выкладки по правилам: подключение, выбранное руками, значит «туда и только туда».
---Alter-скрипты — всегда на один сервер, даже с «-- master».
---@return { conn: table, databases: string[] }[]? others nil — какой-то сервер не ответил
---@return string? why
function M.other_servers(file, conn, dbs, list)
  -- строка цели называет один сервер — значит «туда и только туда», как выбор руками
  if M.pinned(file) then
    return {}
  end
  -- Alter/** — разовые скрипты с данными и схемой, а не объекты: прогон на втором
  -- сервере не «та же процедура и там», а второе изменение данных, которого не просили
  if alter_rule(file) ~= nil then
    return {}
  end
  local shared = vim.tbl_filter(function(db)
    return EVERY_SERVER[db:lower()]
  end, dbs)
  local _, root = repo_path(file)
  local conv = conventions(root)
  if #shared == 0 or not conv then
    return {}
  end
  local seen, out = { [sql.host(conn):lower()] = true }, {}
  for _, e in ipairs(environments(root, conv)) do
    local other = connection_for_server(list, e.server)
    local other_host = other and sql.host(other):lower()
    if other and not seen[other_host] then
      seen[other_host] = true
      local names, err = server_databases(other)
      if not names then
        return nil,
          unanswered(other, err)
            .. " — неизвестно, есть ли там объект; выложить без него: :SqlDeploy! или :SqlDeploy <подключение>"
      end
      local here = {}
      for _, db in ipairs(shared) do
        here[#here + 1] = names[db:lower()]
      end
      if #here > 0 then
        out[#out + 1] = { conn = other, databases = here }
      end
    end
  end
  return out
end

---Запомнить в b:sqltarget, куда правила ведут этот буфер, — для строки статуса.
function M.remember(buf, conn, dbs, how)
  vim.b[buf].sqltarget = { conn = conn.name, host = sql.host(conn), dbs = dbs, how = how }
end

---Текст для строки статуса: «подключение@сервер · базы» или "".
---
---Сам статус ничего не вычисляет: правила ходят на сервер синхронно (список баз, реестр
---usBases), и платить за это на каждой перерисовке или на каждом открытом ради чтения
---файле нельзя. Поэтому показывается только уже известное — b:sqltarget ставят
---mssql.complete (на первом InsertEnter), любая команда слоя (через pick) и
---:SqlWhere. Исключение — окна ответа и запросы: у них b:sqlctx, и там нужен только
---хост подключения из .env, это дёшево.
function M.statusline()
  local ctx = vim.b.sqlctx
  local t = vim.b.sqltarget
  if ctx and ctx.conn then
    -- запрос живёт долго, ключ — на случай, если подключение в нём сменят
    local key = ctx.conn .. "/" .. (ctx.db or "")
    if not t or t.key ~= key then
      local ok, conn = pcall(function()
        return sql.by_name(sql.connections(ctx.file or ""), ctx.conn)
      end)
      t = { key = key, conn = ctx.conn, host = ok and conn and sql.host(conn) or "", dbs = { ctx.db } }
      vim.b.sqltarget = t
    end
  end
  if not t then
    return ""
  end
  local dbs = #t.dbs > 0 and table.concat(t.dbs, ",") or "?"
  return ("%s@%s · %s"):format(t.conn, t.host ~= "" and t.host or "?", dbs)
end

---Где искать объект для просмотра: базы файла плюс база из URL подключения.
---
---Правила знают, куда файл выкладывать, а не где смотреть. gK на файле из ics_ua97/** с
---crocus_dev упирался в «нужна база ics_ua97», а на файле из ServiceControle/** искал
---только в ServiceControle, хотя объект мог быть и в Crocus. Поэтому база подключения
---тоже в списке, а место её зависит от того, кто выбрал подключение. lookup
---останавливается на первой базе, где объект нашёлся, и порядок решает: ccCommands —
---таблица в ServiceControle и вьюха в Crocus.
---  выбрали руками (gK) — сначала она: crocus_dev и значит «смотреть в Crocus»;
---  по правилам (K)     — в конце: сначала базы файла, она — если там пусто.
---@param first boolean? подключение выбрано руками
---@return string[] dbs, string? how
---@return boolean fallback правила баз не дали, осталась только база из URL
function M.search_order(dbs, how, url_db, first)
  if url_db == "" then
    return dbs, how, false
  end
  local rest = vim.tbl_filter(function(db)
    return db:lower() ~= url_db:lower()
  end, dbs)
  if first then
    return vim.list_extend({ url_db }, rest),
      "база подключения" .. (#rest > 0 and (", потом " .. (how or "")) or ""),
      false
  end
  if #rest < #dbs then
    return dbs, how, false -- она уже среди баз файла, и место её там и есть
  end
  if #dbs == 0 then
    return { url_db }, "база из URL, " .. (how or "правила базы не дали"), true
  end
  return vim.list_extend(rest, { url_db }), how .. ", потом база из URL", false
end

---Спросить базу на сервере подключения. Первыми — preferred (если они есть на этом
---сервере), за ними база из URL, дальше все остальные базы сервера.
function M.choose_db(conn, preferred, cb)
  local notify = sql.notifier("SqlQuery")
  local names, err = M.databases(conn)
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

---Подключение и базы для файла: сначала по правилам, а если однозначно не выходит —
---спрашиваем. Форма одна на все команды, поэтому всё различие вынесено в opts.
---@param opts table
---  file     — файл, для которого решаем (из ctx.file, если контекст есть)
---  ctx      — контекст буфера (b:sqlctx): окно ответа и буфер запроса привязаны к
---             подключению и базе, в которых уже смотрели, — их и переиспользуем
---  bang     — подключение спросить в любом случае
---  name     — подключение названо явно, аргументом команды
---  database — база названа явно, аргументом команды
---  prompt   — заголовок списка подключений
---  hint     — что дописать к ошибке «не определена база»
---  url_fallback — дописать в конец базу из URL подключения (а если правила базы не
---             дали — взять только её); для просмотра (K, gK, запрос), но не для
---             выкладки: там это значило бы «не туда»
---  title    — заголовок уведомлений
---@param cb fun(conn: table, databases: string[], file: string, how: string?)
function M.pick(opts, cb)
  local notify = sql.notifier(opts.title)
  local ctx = opts.ctx
  -- имя буфера ответа — не файл, а запрос лежит вне проекта: .env ищем по исходному файлу
  local file = (ctx and ctx.file) or opts.file or ""
  local list = sql.connections(file)
  if #list == 0 then
    return notify(sql.NO_CONNECTIONS, vim.log.levels.ERROR)
  end

  local function go(conn)
    if not conn then
      return notify("отменено")
    end
    local dbs, how, failed
    if opts.database and opts.database ~= "" then
      dbs, how = { opts.database }, "база указана явно"
    elseif ctx and ctx.db and ctx.conn == conn.name then
      dbs, how = { ctx.db }, "база окна"
    else
      dbs, how, failed = M.resolve_databases(file, conn, list)
    end
    -- и при url_fallback: молчащий сервер — не повод уйти в базу из URL
    if failed then
      return notify(how, vim.log.levels.ERROR)
    end
    -- для статуса — то, что дали правила, без базы из URL: статус показывает, куда
    -- уедет файл, а не где ещё поищут объект
    local rule_dbs, rule_how, fallback = dbs, how, false
    if opts.url_fallback and not opts.database then
      dbs, how, fallback = M.search_order(dbs, how, sql.url_db(conn), opts.bang)
    end
    if #dbs == 0 then
      return notify(
        "не определена база" .. (how and (": " .. how) or "") .. (opts.hint or ""),
        vim.log.levels.ERROR
      )
    end
    -- в статус — только то, что дали правила: подключение, выбранное руками (!) или
    -- названное аргументом, следующая команда без ! уже не повторит
    -- (и не запасная база из URL: выкладка туда не пойдёт)
    if
      not (ctx or opts.bang or opts.name or opts.database or fallback)
      and file ~= ""
      and vim.api.nvim_buf_get_name(0) == file
    then
      M.remember(0, conn, rule_dbs, rule_how)
    end
    cb(conn, dbs, file, how)
  end

  if opts.name then
    -- без if тут был бы and/or: go() возвращает nil, и «нет подключения» печаталось
    -- бы даже после удачного выбора
    local conn = sql.by_name(list, opts.name)
    if not conn then
      return notify("нет подключения " .. opts.name, vim.log.levels.ERROR)
    end
    return go(conn)
  end
  if not opts.bang then
    -- подключение окна важнее правил: в нём могли выбрать другое вручную, и K внутри
    -- ответа должен остаться там же, а не уехать обратно по правилам файла
    local conn, why = ctx and ctx.conn and sql.by_name(list, ctx.conn), nil
    if not conn then
      conn, why = M.resolve_connection(file, list)
    end
    if conn then
      return go(conn)
    end
    if why then
      notify(why, vim.log.levels.ERROR)
    end
  end
  sql.select(list, opts.prompt or "Подключение:", go, file)
end

function M.setup()
  -- Списки баз, реестр usBases и repo-conventions.json читаются один раз за сессию:
  -- меняются они редко, а запрос к серверу синхронный. Но если базу только что
  -- завели или поправили правила, перезапускать nvim ради этого не надо.
  vim.api.nvim_create_user_command("SqlCacheClear", function()
    db_cache, mask_cache, json_cache, failures = {}, {}, {}, {}
    -- иначе статус продолжал бы показывать то, что вышло по старым правилам
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.b[buf].sqltarget and not vim.b[buf].sqlctx then
        vim.b[buf].sqltarget = nil
      end
    end
    sql.notify("кэш баз и правил сброшен")
  end, { desc = "Забыть списки баз, реестр usBases и repo-conventions.json" })

  -- То же, что покажет статус, но с объяснением, откуда взялась база; заодно заполняет
  -- статус для файла, в котором ещё ничего не делали.
  vim.api.nvim_create_user_command("SqlWhere", function(o)
    M.pick({
      file = vim.api.nvim_buf_get_name(0),
      ctx = vim.b.sqlctx,
      bang = o.bang,
      title = "SqlWhere",
    }, function(conn, dbs, _, how)
      sql.notify(
        ("%s (%s)\nбазы: %s\n%s"):format(conn.name, sql.host(conn), table.concat(dbs, ", "), how or ""),
        vim.log.levels.INFO,
        "SqlWhere"
      )
    end)
  end, { bang = true, desc = "Куда пойдут команды SQL для этого файла" })
  vim.keymap.set("n", "<leader>di", "<cmd>SqlWhere<cr>", { desc = "Подключение и база файла" })
end

return M
