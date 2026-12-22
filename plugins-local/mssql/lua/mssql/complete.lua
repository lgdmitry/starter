-- Дополнение из базы (vim-dadbod-completion) в обычных .sql файлах репозитория.
--
-- vim-dadbod-completion знает, куда идти, только из b:db (или w:/t:/g:db, $DATABASE_URL).
-- Раньше b:db ставил лишь буфер запроса, так что в файлах процедур из базы не
-- дополнялось ничего — ни таблицы, ни колонки по алиасу (`from Document d` ... `d.`);
-- то, что всплывало, было словами из буфера. Здесь b:db берётся по тем же правилам,
-- что и у :SqlDeploy (mssql.target), но без вопросов: неоднозначно — значит без
-- дополнения из базы, а не окно выбора посреди набора текста.
--
-- Почему на первой правке в insert (TextChangedI), а не на открытии файла: и правила
-- (список баз, реестр usBases), и первый запрос плагина (список таблиц) ходят на сервер,
-- а файлы из сессии открываются на старте, когда пароли ещё не дочитаны
-- (config.sqldbs). Платить за них стоит только за файлы, которые правят. Раньше было
-- на InsertEnter, но в insert попадают и случайно, а это поход на сервер (и вопрос
-- пароля) без нужды. Набор ответа не ждёт (sql.async); рывок остаётся только от первого
-- запроса плагина, один раз на буфер и лишь когда сервер уже отвечает.
--
-- Колонок в больших базах (ics_ua97 — 17 тыс.) больше порога плагина (10000), поэтому
-- их он тянет по таблице при первом `алиас.` и асинхронно: на самый первый `d.` меню
-- пустое, колонки появляются со следующей буквой.

local sql = require("mssql.conn")
local target = require("mssql.target")

local M = {}

---Через сколько миллисекунд снова спрашивать сервер, который не ответил.
M.retry_ms = 60000

local runs = 0

local function now()
  return vim.uv.hrtime() / 1e6
end

---Идёт внутри sql.async: сервер может отвечать секундами (а молчащий — весь тайм-аут),
---и набор текста этого не ждёт.
local function attach(buf)
  -- b:sqlcomplete_tried: строка — уже пробовали или пробуем прямо сейчас (иначе правила
  -- гонялись бы на каждой набранной букве), число — сервер молчал, раньше не повторять
  local tried = vim.b[buf].sqlcomplete_tried
  if vim.b[buf].db or type(tried) == "string" or (type(tried) == "number" and now() < tried) then
    return
  end
  runs = runs + 1
  local run = "run " .. runs
  vim.b[buf].sqlcomplete_tried = run
  local file = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or file == "" then
    return
  end

  ---Нужен ли ещё результат: пока ждали, буфер могли закрыть, поставить ему b:db или
  ---сменить подключение (mssql.query сбрасывает b:sqlcomplete_tried).
  local function wanted()
    return vim.api.nvim_buf_is_valid(buf) and vim.b[buf].db == nil and vim.b[buf].sqlcomplete_tried == run
  end
  local function later()
    vim.b[buf].sqlcomplete_tried = now() + M.retry_ms
  end
  ---b:db — только когда сервер ответил на список баз: первый список таблиц плагин
  ---запрашивает синхронно, как только видит b:db.
  local function connect(conn, database)
    local names = target.databases(conn)
    if not wanted() then
      return false
    end
    if not names then
      later()
      return false
    end
    vim.b[buf].db = sql.with_database(conn.url, database)
    return true
  end
  ---Список таблиц — сразу, не дожидаясь, пока плагин попросит его сам.
  local function fetch()
    pcall(vim.fn["vim_dadbod_completion#fetch"], buf)
  end

  -- постоянный запрос со строкой подключения (mssql.query): база записана в нём самом
  local ctx = vim.b[buf].sqlquery == "file" and vim.b[buf].sqlctx
  if ctx and ctx.conn then
    local ok, conn = pcall(function()
      return sql.by_name(sql.connections(ctx.file), ctx.conn)
    end)
    if ok and conn and connect(conn, ctx.db) then
      fetch()
    end
    return
  end
  local ok, t, _, failed = pcall(target.resolve, file)
  if not wanted() then
    return
  end
  if failed then
    return later()
  end
  -- сторож может дать несколько баз (datagroup + ics_ua97) — схема у них общая,
  -- для подсказок хватит первой
  if not (ok and t and connect(t.conn, t.dbs[1])) then
    return
  end
  -- правила уже отработали — пусть статус покажет, куда они привели
  target.remember(buf, t.conn, t.dbs, t.how)
  fetch()
end

function M.setup()
  vim.api.nvim_create_autocmd("TextChangedI", {
    group = vim.api.nvim_create_augroup("sqlcomplete", { clear = true }),
    callback = function(ev)
      if vim.bo[ev.buf].filetype == "sql" then
        sql.async(function()
          attach(ev.buf)
        end)
      end
    end,
  })
end

return M
