-- :SqlRun — выполнить буфер или выделение; здесь же строка `-- sqlquery:`, секции и
-- выполнение частей по очереди (ими пользуется и выгрузка, mssql.export).
--
-- Дырка, которую он закрывает: :SqlDeploy выкладывает файл целиком, :SqlDef/:SqlRows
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
-- Клавиши глобальные (группа <leader>d, см. plugins/which-key.lua):
--   <leader>dx   — выполнить выделенное (в визуальном режиме)
--   <F5>         — то же (клавиши самого буфера запроса — в mssql.query)
--   <leader>dc   — прервать выполняющийся sqlcmd (:SqlCancel, см. mssql.conn)
-- С ! (:SqlRun!) спрашиваются подключение и база.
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
function M.command_range(opts)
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

---Куда идти: в запросе и в окне ответа — ровно то, к чему они привязаны, иначе как
---у :SqlDeploy. С ! после подключения спрашивается и база: подключение в
---config.sqldbs одно на сервер, и выбрать его — ещё не значит выбрать базу (раньше
---в .env на каждую базу было своё подключение, и выбор подключения её и задавал).
function M.pick(bang, cb)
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
    target.choose_db(conn, dbs, function(db)
      cb(conn, db, file)
    end)
  end)
end

---Готовые части запроса: что и на какой сервер уйдёт — для :SqlRun, :SqlExport и
---выгрузки пачкой это решается здесь. Заголовки ниже первой строки — по части на секцию,
---иначе (и с bang: заголовки не в счёт) весь текст идёт в одно выбранное место.
---req.pick(bang, cb(conn, database, file)) спрашивает, куда идти; req.file — файл, по
---которому ищут подключения секций; req.fail — подключение секции не нашлось.
---@param req { all: string[], line1: integer, line2: integer, text: string[]?, bang: boolean?, file: string, pick: function, fail: function? }
---@param cb fun(parts: { conn: table, db: string, lines: string[] }[], file: string, sectioned: boolean)
function M.resolve_parts(req, cb)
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
function M.join_answers(parts)
  local out = {}
  for _, p in ipairs(parts) do
    out[#out + 1] = M.header({ conn = p.conn.name, db = p.db })
    out[#out + 1] = (p.text:gsub("%s+$", "")) .. "\n"
  end
  return table.concat(out, "\n")
end

---Выполнить части по очереди, каждую на своём подключении. По очереди, а не разом:
---крутилка одна, и <leader>dc обрывает цепочку целиком (после отмены колбэк sql.run не
---зовётся, и следующая часть не стартует).
---request(part, i) — параметры sql.run без подключения и базы. answered(code, part,
---answers) зовётся после каждой части; false — дальше не идти. finished(answers) — все
---части выполнены.
---@param parts { conn: table, db: string, lines: string[] }[]
function M.run_parts(parts, request, answered, finished)
  local answers = {}
  local function step(i)
    local part = parts[i]
    if not part then
      return finished(answers)
    end
    local params = request(part, i)
    params.conn, params.db = part.conn, part.db
    sql.run(params, function(code, text)
      answers[#answers + 1] = { conn = part.conn, db = part.db, text = text }
      if answered(code, part, answers) ~= false then
        step(i + 1)
      end
    end)
  end
  step(1)
end

---Выполнить части и показать ответы одним окном — :SqlRun. Ошибка sqlcmd не
---останавливает: о ней сообщаем и идём дальше. sectioned — части пришли из секций: тогда
---ответы под заголовками, даже если от выделения осталась одна.
local function run_and_show(parts, file, sectioned)
  local origin = sqlwin.origin()
  M.run_parts(parts, function(part, i)
    local progress = sectioned
        and ("выполняется на %s/%s (%d из %d)… (<leader>dc — отменить)"):format(
          part.conn.name,
          part.db,
          i,
          #parts
        )
      or ("выполняется на %s/%s… (<leader>dc — отменить)"):format(part.conn.name, part.db)
    return {
      lines = part.lines,
      opts = { width = 8000, trunc = M.column_width },
      -- не разовое уведомление, а живущее до ответа: запрос может думать десятки
      -- секунд, и всё это время единственный признак работы — эта крутилка
      progress = progress,
      title = "SqlQuery",
    }
  end, function(code, part)
    if code ~= 0 then
      notify(("sqlcmd вернул %d (%s/%s)"):format(code, part.conn.name, part.db), vim.log.levels.ERROR)
    end
  end, function(answers)
    local first = parts[1]
    sqlwin.show({
      kind = "query",
      title = sectioned and ("запрос @ %d секций"):format(#parts)
        or ("запрос @ %s/%s"):format(first.conn.name, first.db),
      text = sectioned and M.join_answers(answers) or answers[1].text,
      ctx = { file = file, conn = first.conn.name, db = first.db },
      filetype = "",
      bottom = true,
      origin = origin,
    })
  end)
end

---Файл, по которому ищут подключения секций: у окна и запроса — из b:sqlctx.
function M.source_file()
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
  local all, line1, line2, text = M.command_range(opts)
  local lines = vim.list_slice(text, line1, line2)
  if vim.trim(table.concat(lines, "\n")) == "" then
    return notify("нечего выполнять", vim.log.levels.WARN)
  end

  local req = { all = all, line1 = line1, line2 = line2, text = text, bang = opts.bang }
  req.file, req.pick = M.source_file(), M.pick
  M.resolve_parts(req, run_and_show)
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

---Правая часть x-клавиши: command по выделенному (см. run_selection).
function M.visual(command, bang)
  return function()
    run_selection(command, bang or false)
  end
end

function M.setup()
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { desc = desc })
  end
  map("x", "<leader>dx", M.visual(M.run), "Выполнить выделенный запрос")
  map("x", "<F5>", M.visual(M.run), "Выполнить выделенный запрос")

  vim.api.nvim_create_user_command("SqlRun", M.run, {
    bang = true,
    range = true,
    desc = "Выполнить буфер или выделение через sqlcmd (! — выбрать подключение и базу)",
  })
end

return M
