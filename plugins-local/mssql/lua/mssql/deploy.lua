-- :SqlDeploy — выложить текущий .sql файл в базу через sqlcmd.
--
-- Зачем отдельная команда, а не dadbod: dadbod вызывает sqlcmd без -f
-- (autoload/db/adapter/sqlserver.vim), а sqlcmd без этого флага читает файл в
-- ANSI-кодировке консоли — кириллица в теле объекта приезжает в базу битой.
-- Здесь sqlcmd явно получает -f i:65001, а вдобавок -b/-r (ненулевой код
-- возврата при ошибке), выбор сервера и баз — в :DB этого нет.
--
-- Куда выкладывать — по правилам репозитория, см. mssql.target.
--
-- Несохранённый буфер сохраняется сам: sqlcmd читает файл с диска, и без этого
-- выложилась бы предыдущая версия — молча и незаметно.
--
-- Подключение можно назвать явно: :SqlDeploy! или :SqlDeploy <подключение> [база].
-- В постоянном запросе (mssql.query) подключение и база — его собственные (b:sqlctx).
-- Файл с секциями (`-- sqlquery:` ниже первой строки, см. mssql.query) без выбранного
-- подключения не выкладывается.
--
-- В sql-буферах: <leader>dd (и <F5>, в том числе из insert) — выложить,
-- <leader>dD — выложить, выбрав подключение,
-- <leader>dc — прервать выкладку (:SqlCancel, см. mssql.conn).
--
-- Пачкой: :SqlDeployFiles <файлы> и то же <leader>dd по выделенным (Tab) записям в
-- snacks-пикере и explorer (действие заведено в lua/plugins/snacks.lua); с выбором
-- подключения — :SqlDeployFiles! и <leader>dD там же.
--
-- Объекты коммита: :SqlDeployCommit [коммит] — из коммита только _FNC (_FN) и _VIW,
-- потом _TRG, потом _PRC; по правилам выкладки те же, что у <leader>dd. Клавиша <leader>dC —
-- HEAD; с другим коммитом — :SqlDeployCommit <коммит>.

local sql = require("mssql.conn")
local target = require("mssql.target")
local sqlwin = require("mssql.win")
local query = require("mssql.query")

local M = {}

local notify = sql.notifier("SqlDeploy")

---Кодировка входного файла для sqlcmd. Почти все файлы репозиториев — utf-8, но
---встречаются старые в cp1251, и названные utf-8 они приезжали в базу с битой
---кириллицей. Поэтому без BOM смотрим на байты всего файла: не utf-8 — значит cp1251.
---utf-16 с BOM sqlcmd читает сам.
---@return string? codepage значение для -f; nil — кодировка не поддерживается
---@return string? errmsg
local function input_codepage(path)
  local f, ferr = io.open(path, "rb")
  if not f then
    return nil, ferr
  end
  local bytes = f:read("*a") or ""
  f:close()
  local b1, b2, b3, b4 = bytes:byte(1, 4)
  -- UTF-32 проверяем первым: первые два байта UTF-32LE BOM совпадают с UTF-16LE BOM
  if
    (b1 == 0xFF and b2 == 0xFE and b3 == 0x00 and b4 == 0x00)
    or (b1 == 0x00 and b2 == 0x00 and b3 == 0xFE and b4 == 0xFF)
  then
    return nil, "UTF-32 sqlcmd не читает — перекодируйте файл в utf-8 или utf-16"
  end
  if (b1 == 0xFE and b2 == 0xFF) or (b1 == 0xFF and b2 == 0xFE) then
    -- utf-16 с BOM: вход sqlcmd распознаёт сам, задать остаётся только кодировку вывода
    return "o:65001"
  end
  -- BOM важнее проверки: файл сам назвал себя utf-8, и один битый байт не повод читать
  -- всю кириллицу как cp1251
  if (b1 == 0xEF and b2 == 0xBB and b3 == 0xBF) or sql.is_utf8(bytes) then
    return "i:65001"
  end
  return "i:1251"
end

---Имена подключений шагов без повторов — для заголовка окна с ответом.
local function conn_names(steps)
  local seen, names = {}, {}
  for _, step in ipairs(steps) do
    if not seen[step.conn.name] then
      seen[step.conn.name] = true
      names[#names + 1] = step.conn.name
    end
  end
  return names
end

---Куда едет файл задания: свой сервер и другие серверы из also.
local function targets(job)
  return vim.list_extend({ { conn = job.conn, databases = job.databases } }, job.also or {})
end

---Имя объекта по пути файла: без папок и суффикса вида.
local function object_name(path)
  return (vim.fs.basename(path):gsub("_%a+%.[sS][qQ][lL]$", "")):lower()
end

---Слова и имена в коде файла (в нижнем регистре) — без комментариев и строк.
---@return table<string, boolean>
local function code_words(text)
  -- require здесь: sqlkit — другой плагин, и порядок их загрузки нам не известен
  local token = require("sqlkit.token")
  local words = {}
  for _, tok in ipairs(token.flatten(token.tokenize(sql.strip_bom(text), 4))) do
    if tok.k == "word" then
      words[tok.s:lower()] = true
    elseif tok.k == "ident" then
      words[tok.s:sub(2, -2):lower()] = true
    end
  end
  return words
end

---git в корне репозитория; core.quotepath=off — иначе кириллические имена придут
---в кавычках с escape-последовательностями и не совпадут с путями на диске.
---@return string[]? lines
---@return string? errmsg
local function git(root, args)
  local cmd = { "git", "-C", root, "-c", "core.quotepath=off" }
  vim.list_extend(cmd, args)
  local res = vim.system(cmd, { text = true }):wait()
  if res.code ~= 0 then
    return nil, vim.trim(res.stderr or "")
  end
  return vim.split(res.stdout or "", "\n", { trimempty = true })
end

---INSTEAD OF триггеры вью, удалённых выкладкой: DROP VIEW сносит и их, а лежат они
---отдельными файлами, часто в другой папке, и сама команда об этом молчала бы. Не git —
---не знаем, что искать, и молчим.
---@param steps table[] шаги выкладки; started — sqlcmd запускался, ok — шаг прошёл
---@return string[] пути от корня репозитория
local function dropped_triggers(steps)
  -- по файлу вью — номера запущенных шагов: упавший тоже считается, DROP мог успеть
  local views, order = {}, {}
  for i, s in ipairs(steps) do
    if s.started and s.file:lower():sub(-8) == "_viw.sql" then
      if not views[s.file] then
        views[s.file] = {}
        order[#order + 1] = s.file
      end
      table.insert(views[s.file], i)
    end
  end
  ---Выложен ли trigger после вью во все базы, где она удалялась.
  local function redeployed(trigger, ran)
    return vim.iter(ran):all(function(v)
      local ok = false
      for i = v + 1, #steps do
        local s = steps[i]
        if
          s.conn.name == steps[v].conn.name
          and s.database == steps[v].database
          and vim.fs.normalize(s.file):lower() == trigger
        then
          ok = s.ok == true
        end
      end
      return ok
    end)
  end
  local listed, found, seen = {}, {}, {}
  for _, view in ipairs(order) do
    local words = code_words(sql.read_file(view))
    local root = words.drop and words.view and vim.fs.root(view, ".git")
    if root then
      -- один вызов на репозиторий, а не на вью: git на большом дереве не мгновенный
      if listed[root] == nil then
        listed[root] = git(root, { "ls-files", "--", ":(icase)*_TRG.sql" }) or false
      end
      local want = object_name(view) .. "_trg.sql"
      for _, name in ipairs(listed[root] or {}) do
        local path = root .. "/" .. name
        if
          not seen[path]
          and vim.fs.basename(name):lower() == want
          and code_words(sql.read_file(path)).instead
          and not redeployed(vim.fs.normalize(path):lower(), views[view])
        then
          seen[path] = true
          found[#found + 1] = name
        end
      end
    end
  end
  return found
end

---Выкладывает по очереди: каждый файл — в каждую свою базу, до первой ошибки. Баз
---обычно несколько (маска часто называет их пачкой: 0x3000000 -> DataGroup + ICS_UA97),
---и объект должен появиться во всех; файлов больше одного, когда выкладывают выделенное в
---пикере (см. M.deploy_files).
---
---also — другие серверы для того же файла (icsMaster живёт и на datagroup, и на
---биллинге, см. mssql.target.other_servers): туда идут те же шаги, только в свои базы.
---@param jobs { conn: table, databases: string[], file: string, how: string?, also: { conn: table, databases: string[] }[]? }[]
local function run_jobs(jobs)
  local steps = {}
  for _, job in ipairs(jobs) do
    local codepage, cperr = input_codepage(job.file)
    if not codepage then
      return notify(
        vim.fn.fnamemodify(job.file, ":t")
          .. ": "
          .. (cperr or "не удалось определить кодировку файла"),
        vim.log.levels.ERROR
      )
    end
    for _, t in ipairs(targets(job)) do
      for _, database in ipairs(t.databases) do
        steps[#steps + 1] = { conn = t.conn, database = database, file = job.file, codepage = codepage }
      end
    end
  end
  if #steps == 0 then
    return
  end

  local single = #jobs == 1
  local what = single and vim.fn.fnamemodify(jobs[1].file, ":t") or ("файлов: " .. #jobs)
  -- для пачки в заголовке только сервер(ы): базы у каждого файла свои, перечислять
  -- их все — строка, которую никто не прочитает
  local target_name = table.concat(conn_names(steps), ", ")
  if single then
    local parts = {}
    for _, t in ipairs(targets(jobs[1])) do
      parts[#parts + 1] = t.conn.name .. " / " .. table.concat(t.databases, ", ")
    end
    target_name = table.concat(parts, "; ")
  end
  -- серверов несколько — в «не выложилось» база без сервера непонятна: icsMaster на обоих
  local many_servers = #conn_names(steps) > 1
  -- не разовое уведомление, а живущее до конца выкладки: sqlcmd на большом файле
  -- думает долго, а на нескольких базах ещё и по разу на каждую — без крутилки
  -- между «выкладываю» и «готово» непонятно, идёт что-то или уже нет
  local done, step_msg = sql.progress(
    single and ("%s -> %s (%s, <leader>dc — отменить)"):format(what, target_name, jobs[1].how or "?")
      or ("выкладываю %s (<leader>dc — отменить)"):format(what),
    "SqlDeploy"
  )

  ---Шаг для сообщения: файл, база и сервер — только те, что различают шаги.
  local function label(s)
    return (single and "" or vim.fn.fnamemodify(s.file, ":t") .. " / ")
      .. (many_servers and (s.conn.name .. "/") or "")
      .. s.database
  end

  local lines, origin = {}, sqlwin.origin()
  local failed, skipped = nil, {}
  local cancelled = false
  local function finish()
    done()
    if #lines > 0 then
      sqlwin.show({
        kind = "deploy",
        title = what .. " @ " .. target_name,
        lines = lines,
        ctx = { file = steps[1].file, conn = steps[1].conn.name, db = steps[1].database },
        filetype = "",
        bottom = true,
        -- курсор остаётся в файле, если деплой прошёл, и переходит в вывод,
        -- если sqlcmd вернул ошибку — её сразу надо читать
        focus = failed ~= nil,
        origin = origin,
      })
    end
    if cancelled then
      -- отдельным сообщением, а не «готово»: часть баз осталась со старой версией
      -- объекта, а та, на которой прервали, — вообще неизвестно с какой
      notify("прервано: " .. what .. " -> " .. target_name, vim.log.levels.WARN)
    elseif not failed then
      notify("готово: " .. what .. " -> " .. target_name)
    else
      local rest = #skipped > 0 and ("\nне дошло до: " .. table.concat(skipped, ", ")) or ""
      notify("не выложилось: " .. failed .. rest, vim.log.levels.ERROR)
    end
    local triggers = dropped_triggers(steps)
    if #triggers > 0 then
      notify(
        "вместе с вью удалены её INSTEAD OF триггеры, выложите следом: "
          .. table.concat(triggers, ", "),
        vim.log.levels.WARN
      )
    end
  end
  local function step(i)
    local cur = steps[i]
    if not cur then
      return vim.schedule(finish)
    end
    local name = vim.fn.fnamemodify(cur.file, ":t")
    if #steps > 1 then
      step_msg(("%s -> %s/%s (%d из %d)"):format(name, cur.conn.name, cur.database, i, #steps))
    end
    local args = sql.args({ input = cur.file, codepage = cur.codepage, stderr = true })
    local started = sql.sqlcmd(cur.conn, cur.database, args, function(code, text, stopped)
      if #steps > 1 then
        lines[#lines + 1] = ("===== %s @ %s/%s ====="):format(name, cur.conn.name, cur.database)
      end
      vim.list_extend(lines, vim.split(text, "\n", { trimempty = true }))
      if stopped then
        -- отменили — до остальных шагов не идём, показываем то, что успело выложиться
        cancelled = true
        return vim.schedule(finish)
      end
      cur.ok = code == 0
      if code ~= 0 then
        -- дальше не идём: следующий файл или база обычно рассчитывают на этот шаг
        -- (данные — после схемы), и выложенное поверх ошибки чинить дольше
        failed = label(cur) .. " (код " .. code .. ")"
        skipped = vim.tbl_map(label, vim.list_slice(steps, i + 1))
        return vim.schedule(finish)
      end
      vim.schedule(function()
        step(i + 1)
      end)
    end)
    cur.started = started ~= nil
    if not started then
      -- колбэка не будет; дальше — как после шага с ошибкой, чтобы не пропал вывод
      -- уже выполненных
      failed = label(cur) .. " (sqlcmd не запустился)"
      skipped = vim.tbl_map(label, vim.list_slice(steps, i + 1))
      vim.schedule(finish)
    end
  end
  step(1)
end

---Один файл — форма колбэка mssql.target.pick.
---@param by_rules boolean подключение выбрано правилами — тогда и на другие серверы
local function runner(by_rules)
  return function(conn, databases, file, how)
    local also = {}
    if by_rules then
      local others, why = target.other_servers(file, conn, databases, sql.connections(file))
      if not others then
        return notify(why, vim.log.levels.ERROR)
      end
      also = others
    end
    run_jobs({ { conn = conn, databases = databases, file = file, how = how, also = also } })
  end
end

---Почему файл с секциями `-- sqlquery:` не выкладывается без выбранного подключения:
---выкладка секций не выполняет и увела бы весь текст на одно, в том числе то, что
---написано под другим.
---@param line integer строка заголовка
local function sections_refusal(line)
  return ("заголовок секции в строке %d: секции выполняет :SqlRun, каждую на своём подключении; "):format(
    line
  ) .. "выложить всё в одно место — :SqlDeploy! или :SqlDeploy <подключение>"
end

---Загруженный буфер этого файла. Ищем перебором, а не через bufnr(): тот матчит имя
---как шаблон и на коротком пути найдёт не тот буфер.
---@return integer?
local function loaded_buffer(file)
  local want = vim.fs.normalize(file):lower()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.fs.normalize(vim.api.nvim_buf_get_name(buf)):lower() == want then
      return buf
    end
  end
end

---Строки файла для поиска секций: из буфера, если он открыт (несохранённые правки тоже
---уедут — выкладка их сохраняет), иначе с диска.
local function current_lines(file)
  local buf = loaded_buffer(file)
  if buf then
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  return vim.split(sql.read_file(file), "\n", { plain = true })
end

---Записывает файл, если он открыт в изменённом буфере: sqlcmd читает диск, и без
---этого выложилась бы прошлая версия — молча и незаметно.
---@return string? errmsg
local function save_if_modified(file)
  local buf = loaded_buffer(file)
  if buf and vim.bo[buf].modified then
    local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
      vim.cmd.write()
    end)
    if not ok then
      return "не сохранился буфер: " .. tostring(err)
    end
  end
end

---@param opts table аргументы команды: [1] — имя подключения, [2] — база;
---с ! подключение всегда спрашивается, без ! выбирается само, когда это однозначно
function M.deploy(opts)
  if sql.many_cursors("SqlDeploy") then
    return
  end
  local file = vim.api.nvim_buf_get_name(0)
  if file == "" or vim.bo.buftype ~= "" then
    return notify("нет файла в буфере", vim.log.levels.ERROR)
  end
  -- до сохранения: клавиши глобальные, и промах по буферу (.md из папки базы) не должен
  -- ни уехать в sqlcmd, ни даже записаться
  if file:lower():sub(-4) ~= ".sql" then
    return notify("не .sql, не выкладывается: " .. vim.fn.fnamemodify(file, ":t"), vim.log.levels.WARN)
  end
  -- с ! или с названным подключением человек сам выбрал, куда
  if not (opts.bang or opts.fargs[1]) then
    local line = query.section_below(vim.api.nvim_buf_get_lines(0, 0, -1, false))
    if line then
      return notify(vim.fn.fnamemodify(file, ":t") .. ": " .. sections_refusal(line), vim.log.levels.ERROR)
    end
  end
  local err = save_if_modified(file)
  if err then
    return notify(err, vim.log.levels.ERROR)
  end
  if not sql.ensure("SqlDeploy") then
    return
  end

  -- Постоянный запрос (mssql.query) лежит вне репозитория — правилам там зацепиться
  -- не за что, и без его b:sqlctx <leader>dd спрашивал подключение, хотя оно записано
  -- первой строкой файла. Контекст без conn (строки подключения нет) — как его нет.
  local ctx = vim.b.sqlctx
  ctx = ctx and ctx.conn and ctx or nil
  local run = runner(not (opts.bang or opts.fargs[1] or ctx))
  target.pick({
    ctx = ctx,
    file = file,
    bang = opts.bang,
    name = opts.fargs[1],
    database = opts.fargs[2],
    prompt = "Выложить " .. vim.fn.fnamemodify(file, ":t") .. " в:",
    hint = ". Можно указать явно: :SqlDeploy <подключение> <база>",
    title = "SqlDeploy",
  }, function(conn, databases, _, how)
    -- pick отдаёт ctx.file, а у постоянного запроса он "": выкладываем сам файл
    run(conn, databases, file, how)
  end)
end

---Выложить сразу несколько файлов: :SqlDeployFiles или <leader>dd по выделенным (Tab)
---записям в пикере/explorer (см. lua/plugins/snacks.lua).
---
---Подключение и базы считаются по правилам, без вопросов: спрашивать по разу на файл
---значило бы цепочку vim.ui.select посреди выкладки, а пачку берут почти всегда из
---одного репозитория, где правила однозначны. Если цель не сошлась хоть для одного
---файла — не выкладываем ничего: выложить половину пачки хуже, чем не начать.
---
---С opts.pick (:SqlDeployFiles!, <leader>dD) подключение спрашивается один раз на всю
---пачку — как :SqlDeploy! для одного файла; базы по-прежнему считаются по правилам,
---но уже для выбранного сервера.
---@param files string[]
---@param opts? { pick: boolean? }
function M.deploy_files(files, opts)
  opts = opts or {}
  if not sql.ensure("SqlDeploy") then
    return
  end
  local sqls, skipped, bad = {}, {}, {}
  for _, file in ipairs(files) do
    local name = vim.fn.fnamemodify(file, ":t")
    if vim.fn.isdirectory(file) == 1 or name:lower():sub(-4) ~= ".sql" then
      skipped[#skipped + 1] = name
    else
      local line = not opts.pick and query.section_below(current_lines(file))
      local err = not line and save_if_modified(file)
      if line then
        bad[#bad + 1] = name .. ": " .. sections_refusal(line)
      elseif err then
        bad[#bad + 1] = name .. ": " .. err
      else
        sqls[#sqls + 1] = file
      end
    end
  end
  if #skipped > 0 then
    notify("не .sql, пропущено: " .. table.concat(skipped, ", "), vim.log.levels.WARN)
  end

  ---@param chosen table? подключение, выбранное вручную; nil — по правилам
  local function build(chosen)
    local jobs = {}
    for _, file in ipairs(sqls) do
      local list = sql.connections(file)
      -- выбранное ищем по имени в .env самого файла: пачка может собраться из разных
      -- проектов, и учётка у одноимённого подключения там своя
      local conn = chosen and sql.by_name(list, chosen.name)
      local t, why
      if chosen and #list > 0 and not conn then
        why = "нет подключения "
          .. chosen.name
          .. ": ни в lua/config/sqldbs.lua, ни в .env проекта"
      else
        t, why = target.resolve(file, list, conn)
      end
      if not t then
        bad[#bad + 1] = vim.fn.fnamemodify(file, ":t") .. ": " .. why
      else
        -- выбранное руками подключение — только туда, как у :SqlDeploy!
        local also, unknown = {}, nil
        if not chosen then
          also, unknown = target.other_servers(file, t.conn, t.dbs, list)
        end
        if also then
          jobs[#jobs + 1] = { conn = t.conn, databases = t.dbs, file = file, how = t.how, also = also }
        else
          bad[#bad + 1] = vim.fn.fnamemodify(file, ":t") .. ": " .. unknown
        end
      end
    end
    if #bad > 0 then
      return notify("ничего не выложено:\n" .. table.concat(bad, "\n"), vim.log.levels.ERROR)
    end
    if #jobs == 0 then
      return notify("нечего выкладывать", vim.log.levels.WARN)
    end
    run_jobs(jobs)
  end

  if not opts.pick or #sqls == 0 or #bad > 0 then
    return build(nil)
  end
  -- список — по первому файлу: пачку почти всегда берут из одного проекта, а если нет,
  -- build() скажет, в каком .env выбранного подключения не нашлось
  local list = sql.connections(sqls[1])
  if #list == 0 then
    return build(nil) -- сообщение про пустой .env соберёт build
  end
  sql.select(list, ("Выложить файлов: %d в:"):format(#sqls), function(conn)
    if not conn then
      return notify("отменено")
    end
    build(conn)
  end, sqls[1])
end

---Порядок видов при выкладке коммита: функции и представления, потом триггеры, потом
---процедуры — процедура, которая читает вью или вызывает триггерную логику, без них не
---создастся. Триггеры обязательно после представлений: DROP VIEW в файле представления
---сносит его INSTEAD OF триггеры. Внутри процедур IP-шные (_IPGet, _IPIns, _IPUpd,
---_IPDel и т.д.) идут первыми: они — точка входа, которую вызывают остальные. _FN —
---старое написание _FNC. Остальные виды (таблицы, alter и т.п.) в эту команду не входят.
local KIND_ORDER = { FNC = 1, FN = 1, VIW = 1, TRG = 2 }
local RANK_IP_PRC = 3
local RANK_PRC = 4

---Ранг файла или nil, если его в коммит выкладывать не нужно. `_IP` с буквой после —
---признак IP-процедуры (`ic_IPgetProfileName` тоже); без `_` перед IP не считается,
---чтобы `TCPIPForCirpack` не попал в первую очередь.
---@param name string
---@return integer?
local function commit_rank(name)
  local kind = name:upper():match("_(%u+)%.SQL$")
  if kind == "PRC" then
    return name:find("_IP%a") and RANK_IP_PRC or RANK_PRC
  end
  return KIND_ORDER[kind or ""]
end

---Функции и представления одного коммита в порядке создания: файл, где упомянут другой
---объект из них же, идёт после него. Без зависимостей и при цикле — порядок git.
---@param group { name: string }[] в порядке git
---@param read fun(name: string): string
local function by_mentions(group, read)
  if #group < 2 then
    return group
  end
  for _, p in ipairs(group) do
    p.object = object_name(p.name)
  end
  for _, p in ipairs(group) do
    local words = code_words(read(p.name))
    p.needs = vim.tbl_filter(function(q)
      return q.object ~= p.object and words[q.object] == true
    end, group)
  end
  local done, out = {}, {}
  local function ready(p)
    return vim.iter(p.needs):all(function(q)
      return done[q]
    end)
  end
  ---Ведут ли невыполненные зависимости from обратно в target.
  local function reaches(from, target, seen)
    for _, q in ipairs(from.needs) do
      if not done[q] and not seen[q] then
        seen[q] = true
        if q == target or reaches(q, target, seen) then
          return true
        end
      end
    end
    return false
  end
  local function first(fits)
    for _, p in ipairs(group) do
      if not done[p] and fits(p) then
        return p
      end
    end
  end
  while #out < #group do
    -- готовых нет — значит цикл: разрываем его на первом по порядку git из тех, что на нём
    local next_one = first(ready) or first(function(p)
      return reaches(p, p, {})
    end)
    done[next_one] = true
    out[#out + 1] = next_one
  end
  return out
end

---Оставляет из путей коммита только _FNC/_FN/_VIW/_TRG/_PRC и ставит их в порядок
---выкладки (см. KIND_ORDER); внутри вида — порядок git, у функций и представлений ещё и
---по упоминаниям друг друга (by_mentions). Регистр суффикса не важен: в репозитории есть
---и .SQL.
---@param names string[] пути файлов коммита
---@param read (fun(name: string): string)? текст файла; без него упоминания не смотрим
---@return string[]
function M.commit_objects(names, read)
  local picked = {}
  for i, name in ipairs(names) do
    local rank = commit_rank(name)
    if rank then
      picked[#picked + 1] = { name = name, rank = rank, idx = i }
    end
  end
  table.sort(picked, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.idx < b.idx
  end)
  if read then
    local group = vim.tbl_filter(function(p)
      return p.rank == KIND_ORDER.VIW
    end, picked)
    -- ранг первой группы — наименьший, так что она занимает начало списка
    for i, p in ipairs(by_mentions(group, read)) do
      picked[i] = p
    end
  end
  return vim.tbl_map(function(p)
    return p.name
  end, picked)
end

---Буфер с файлом изменён и не сохранён: сохранять его при выкладке коммита нельзя —
---выложилось бы не то, что записано в коммите.
local function modified_buffer(file)
  local buf = loaded_buffer(file)
  return buf ~= nil and vim.bo[buf].modified
end

---:SqlDeployCommit [коммит] — выложить объекты коммита (_FNC, _VIW, _TRG, _PRC) по правилам
---<leader>dd. Файлы берутся с диска, поэтому выкладка идёт, только если они совпадают
---с коммитом: иначе в базу уехала бы незакоммиченная правка, которой в коммите нет.
---@param opts table аргументы команды: [1] — коммит (по умолчанию HEAD); ! — как у :SqlDeployFiles!
function M.deploy_commit(opts)
  if sql.many_cursors("SqlDeployCommit") then
    return
  end
  if not sql.ensure("SqlDeployCommit") then
    return
  end
  local commit = opts.fargs[1] or "HEAD"
  local here = vim.api.nvim_buf_get_name(0)
  local dir = here ~= "" and vim.fs.dirname(here) or vim.fn.getcwd()
  local top, terr = git(dir, { "rev-parse", "--show-toplevel" })
  if not top then
    return notify("не git-репозиторий: " .. (terr or "?"), vim.log.levels.ERROR)
  end
  local root = top[1]

  -- у слияния diff-tree не показывает ничего: без этой проверки ответом было бы «нет файлов»
  local parents, perr = git(root, { "rev-list", "--parents", "-n", "1", commit, "--" })
  if not parents then
    return notify("коммит " .. commit .. ": " .. (perr or "?"), vim.log.levels.ERROR)
  end
  if #vim.split(parents[1] or "", " ") > 2 then
    return notify(
      "коммит "
        .. commit
        .. " — слияние: назовите коммит из него — :SqlDeployCommit <коммит>",
      vim.log.levels.WARN
    )
  end

  local changed, cerr =
    git(root, { "diff-tree", "--root", "--no-commit-id", "--name-only", "-r", "--diff-filter=AMR", commit })
  if not changed then
    return notify("коммит " .. commit .. ": " .. (cerr or "?"), vim.log.levels.ERROR)
  end
  local names = M.commit_objects(changed, function(name)
    return sql.read_file(root .. "/" .. name)
  end)
  local skipped = vim.tbl_filter(function(name)
    return not commit_rank(name)
  end, changed)
  local rest = table.concat(skipped, "\n")
  if #names == 0 then
    return notify(
      "в коммите "
        .. commit
        .. " нет _FNC/_VIW/_TRG/_PRC файлов"
        .. (#skipped > 0 and (", не выкладываются:\n" .. rest) or ""),
      vim.log.levels.WARN
    )
  end
  if #skipped > 0 then
    notify("из коммита " .. commit .. " не выкладываются:\n" .. rest, vim.log.levels.WARN)
  end

  local files, problems = {}, {}
  for _, name in ipairs(names) do
    local path = root .. "/" .. name
    if vim.fn.filereadable(path) == 0 then
      problems[#problems + 1] = name .. ": нет на диске"
    elseif modified_buffer(path) then
      problems[#problems + 1] = name .. ": буфер изменён и не сохранён"
    else
      files[#files + 1] = path
    end
  end
  local differs, derr = git(root, vim.list_extend({ "diff", "--name-only", commit, "--" }, names))
  if not differs then
    return notify("сравнение с коммитом: " .. (derr or "?"), vim.log.levels.ERROR)
  end
  for _, name in ipairs(differs) do
    problems[#problems + 1] = name .. ": отличается от коммита"
  end
  if #problems > 0 then
    return notify(
      "коммит "
        .. commit
        .. " не выложен, сначала приведите файлы к коммиту:\n"
        .. table.concat(problems, "\n"),
      vim.log.levels.ERROR
    )
  end

  M.deploy_files(files, { pick = opts.bang })
end

---Дополнение :SqlDeploy <подключение> [база].
local function complete_deploy(lead, line, pos)
  -- разбор команды понимает и «!», и сокращённое имя
  local ok, cmd = pcall(vim.api.nvim_parse_cmd, line:sub(1, pos), {})
  if not ok then
    return {}
  end
  -- при пустом lead дополняется следующий аргумент
  local n = #cmd.args + (lead == "" and 1 or 0)
  if n > 2 then
    return {}
  end
  local list = sql.connections(vim.api.nvim_buf_get_name(0))
  local names = {}
  if n == 1 then
    names = vim.tbl_map(function(c)
      return c.name
    end, list)
  else
    local conn = sql.by_name(list, cmd.args[1])
    names = conn and target.cached_databases(conn) or {}
  end
  return vim.tbl_filter(function(name)
    return name:lower():find(lead:lower(), 1, true) == 1
  end, names)
end

function M.setup()
  -- Клавиши глобальные, а не буферные: группа <leader>d у LazyVim отдана debug, но
  -- extra с dap не подключён, и держать SQL-клавиши только в sql-буферах значило, что
  -- в which-key их не видно, пока не откроешь .sql. Промах по буферу не страшен —
  -- :SqlDeploy выкладывает только .sql, на остальном предупреждает и буфер не трогает.
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { desc = desc })
  end
  map("<leader>dd", "<cmd>SqlDeploy<cr>", "Выложить .sql через sqlcmd")
  map("<leader>dD", "<cmd>SqlDeploy!<cr>", "Выложить .sql, выбрав подключение")
  map("<leader>dC", "<cmd>SqlDeployCommit<cr>", "Выложить _FNC/_VIW/_TRG/_PRC файлы коммита (HEAD)")
  -- <F5> — «запустить» одной клавишей во всех режимах, включая insert (через <leader>
  -- туда не дотянуться, см. mssql.query): в файле — выложить, а в буфере запроса его
  -- перекрывает буферный <F5> — выполнить запрос.
  vim.keymap.set({ "n", "i" }, "<F5>", "<cmd>SqlDeploy<cr>", { desc = "Выложить .sql через sqlcmd" })

  vim.api.nvim_create_user_command("SqlDeploy", M.deploy, {
    nargs = "*",
    bang = true,
    desc = "Выложить текущий .sql файл через sqlcmd (! — выбрать подключение вручную)",
    complete = complete_deploy,
  })

  vim.api.nvim_create_user_command("SqlDeployFiles", function(opts)
    M.deploy_files(
      vim.tbl_map(function(f)
        return vim.fn.fnamemodify(f, ":p")
      end, opts.fargs),
      { pick = opts.bang }
    )
  end, {
    nargs = "+",
    bang = true,
    complete = "file",
    desc = "Выложить несколько .sql файлов через sqlcmd (цели — по правилам; ! — выбрать подключение)",
  })

  vim.api.nvim_create_user_command("SqlDeployCommit", M.deploy_commit, {
    nargs = "?",
    bang = true,
    desc = "Выложить _FNC/_VIW/_TRG/_PRC файлы коммита (по умолчанию HEAD) через sqlcmd; ! — выбрать подключение",
  })
end

return M
