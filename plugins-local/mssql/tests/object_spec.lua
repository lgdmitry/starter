-- Просмотр объектов (mssql.object): только то, что не требует живого сервера.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

local ROOT = t.repo({ name = "objrepo", files = { ["ics_ua97/a_PRC.sql"] = "exec dbo.x" } })
-- база из URL другая: K ищет сначала в базе файла, потом в ней
local SERVERS = { srv = { dbs = { "ics_ua97", "icsMaster" } } }
local CONNS = { { name = "srv_dev", url = "sqlserver://srv/icsMaster" } }

local function setup(reply)
  vim.cmd("silent! only")
  vim.cmd("silent edit! " .. vim.fn.fnameescape(ROOT .. "/ics_ua97/a_PRC.sql"))
  local sql = t.fresh()
  local log = t.stub_sql(sql, SERVERS, CONNS)
  log.sqlcmd = {}
  sql.sqlcmd = function(_, db, _, on_done)
    log.sqlcmd[#log.sqlcmd + 1] = db
    return reply(on_done)
  end
  return require("mssql.object"), log
end

describe("enum и строки не затирают код объекта", function()
  local function code_then(fn)
    local obj = setup(function(on_done)
      on_done(0, "create procedure dbo.x", false)
      return {}
    end)
    obj.define({ fargs = { "dbo.x" } })
    vim.wait(200, function()
      return vim.b.sqlwin ~= nil
    end)
    local code = vim.api.nvim_get_current_buf()
    fn(obj)
    vim.wait(200, function()
      return #vim.api.nvim_tabpage_list_wins(0) == 3
    end)
    eq(3, #vim.api.nvim_tabpage_list_wins(0))
    eq(true, vim.api.nvim_buf_is_valid(code), "код процедуры на месте")
    eq("aside", vim.b.sqlwin.slot)
  end
  it("K на tvID внутри кода — enum внизу", function()
    code_then(function(obj)
      obj.enum({ fargs = { "123" } })
    end)
  end)
  it("строки таблицы из кода — внизу", function()
    code_then(function(obj)
      obj.rows({ fargs = { "dbo.t" } })
    end)
  end)
end)

describe(":SqlDef", function()
  it("отменённый K не показывает окна и не ругается", function()
    local obj, log = setup(function(on_done)
      on_done(1, "", true)
      return {}
    end)
    obj.define({ fargs = { "dbo.x" } })
    vim.wait(100)
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
    eq({}, log.notes)
  end)
  it(
    "не нашлось в первой базе — идёт в следующую, нашлось — окно",
    function()
      local obj, log
      obj, log = setup(function(on_done)
        on_done(0, #log.sqlcmd == 1 and "#NOTFOUND#" or "create procedure dbo.x", false)
        return {}
      end)
      obj.define({ fargs = { "dbo.x" } })
      vim.wait(200, function()
        return #vim.api.nvim_tabpage_list_wins(0) == 2
      end)
      eq({ "ics_ua97", "icsMaster" }, log.sqlcmd)
      eq("icsMaster", vim.b.sqlctx.db)
      eq({}, log.notes)
    end
  )
end)

---setup, где reply видит ещё и текст запроса и базу.
local function server(reply)
  local queries = {}
  local obj, log = setup(function(on_done)
    return {}
  end)
  local sql = require("mssql.conn")
  sql.sqlcmd = function(conn, db, args, on_done)
    local query
    for i, a in ipairs(args) do
      if a == "-Q" then
        query = args[i + 1]
      end
    end
    queries[#queries + 1] = { conn = conn.name, db = db, query = query }
    local code, text = reply(db, query)
    on_done(code, text, false)
    return {}
  end
  return obj, log, queries
end

local function shown()
  vim.wait(200, function()
    return vim.b.sqlwin ~= nil
  end)
end

describe(":SqlRows на объекте, которого в базе нет", function()
  ---Как сервер: select из чужой таблицы без проверки падает, проверка отвечает меткой.
  local function reply(present)
    return function(db, query)
      if db == present then
        return 0, "a b"
      end
      if query:find("object_id(N'", 1, true) then
        return 0, "#NOTFOUND#"
      end
      return 1, "Invalid object name"
    end
  end

  it("идёт в следующую базу, а select спрятан в exec", function()
    local obj, log, queries = server(reply("icsMaster"))
    obj.rows({ fargs = { "dbo.[o'k]" } })
    shown()
    eq({ "ics_ua97", "icsMaster" }, { queries[1].db, queries[2].db })
    eq({}, log.notes)
    eq(
      "set nocount on;\n"
        .. "if object_id(N'[dbo].[o''k]') is null select '#NOTFOUND#';\n"
        .. "else exec(N'select top 1000 * from [dbo].[o''k];');",
      queries[1].query
    )
  end)
  it("нигде нет — понятное сообщение, без окна", function()
    local obj, log = server(reply("-"))
    obj.rows({ fargs = { "dbo.t" } })
    vim.wait(200, function()
      return #log.notes > 0
    end)
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
    t.truthy(log.notes[1].msg:find("не найден в ics_ua97, icsMaster", 1, true), log.notes[1].msg)
  end)
end)

describe("составные имена", function()
  ---Курсор на mark-м вхождении needle в строке line, дальше команда; второе подключение —
  ---к серверу far.
  local function run(command, line, needle, args)
    local obj, log, queries = server(function()
      return 0, "text"
    end)
    local sql = require("mssql.conn")
    sql.connections = function()
      return vim.list_extend(vim.deepcopy(CONNS), { { name = "far_dev", url = "sqlserver://FarHost/fardb" } })
    end
    if line then
      -- строку меняем в чистом буфере, но имя файла оставляем: по нему ищут репозиторий
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { line })
      vim.api.nvim_win_set_cursor(0, { 1, assert(line:find(needle, 1, true)) - 1 })
    end
    obj[command]({ fargs = args or {}, args = args and args[1] or "" })
    vim.wait(200, function()
      return #queries > 0 or #log.notes > 0
    end)
    return queries, log
  end

  ---Что ушло в object_id и в какую базу.
  local function described(line, needle, args)
    local q = run("define", line, needle, args)[1]
    return q and { q.query:match("object_id%(N'(.-)'%);"), q.db }
  end

  it(
    "точки и пробелы в скобках, курсор на любой части и внутри скобок",
    function()
      local line = "select * from dbo.[a.b c] x"
      for _, needle in ipairs({ "dbo", ".[", "[a", "b c", "c]", "] x" }) do
        eq({ "[dbo].[a.b c]", "ics_ua97" }, described(line, needle), needle)
      end
    end
  )
  it("имена в кавычках и ]] внутри скобок", function()
    eq({ "[dbo].[my x]", "ics_ua97" }, described('exec "dbo"."my x"', "my x"))
    eq({ "[a]]b]", "ics_ua97" }, described("select [a]]b] from t", "b]"))
  end)
  it("база..объект — база своя, схема пропущена", function()
    eq({ "[t x]", "my db" }, described("select * from [my db]..[t x]", "t x"))
    eq({ "[t]", "icsMaster" }, described("select * from icsMaster..t", "icsMaster"))
  end)
  it("скобки в литералах имя не захватывают", function()
    eq({ "[dbo].[x]", "ics_ua97" }, described("set @s = '[' + dbo.x + ']'", "x +"))
  end)
  it("аргумент команды разбирается так же", function()
    eq({ "[dbo].[o''k]", "ics_ua97" }, described(nil, nil, { "dbo.[o'k]" }))
  end)
  it("связанный сервер с известным хостом — идём на него", function()
    local q = run("define", "select * from farhost.db2.dbo.t", "dbo")[1]
    eq("far_dev", q.conn)
    eq("db2", q.db)
    eq("[dbo].[t]", q.query:match("object_id%(N'(.-)'%);"))
    shown()
    eq("far_dev", vim.b.sqlctx.conn)
  end)
  it(
    "неизвестный связанный сервер — сообщение, а не одноимённый объект",
    function()
      local queries, log = run("define", "select * from [nope].db2.dbo.t", "dbo")
      eq({}, queries)
      t.truthy(log.notes[1].msg:find("нет подключения к серверу nope", 1, true), log.notes[1].msg)
    end
  )
  it(
    "SqlRows со связанного сервера — по полному имени, без проверки",
    function()
      local q = run("rows", "select * from [nope].[d b]..t", "d b")[1]
      eq("srv_dev", q.conn)
      eq("set nocount on; select top 1000 * from [nope].[d b]..[t];", q.query)
    end
  )
  it("использования — по последней части", function()
    local obj, _, queries = server(function()
      return 0, ""
    end)
    local seen
    local sql = require("mssql.conn")
    sql.run = function(o)
      seen = table.concat(o.lines, "\n")
    end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "select * from nope.db.dbo.[a.b]" })
    vim.api.nvim_win_set_cursor(0, { 1, 14 })
    obj.usages({ args = "", fargs = {} })
    t.truthy(seen and seen:find("like N'%a.b%'", 1, true), seen)
    eq({}, queries)
  end)
  it("файл — по последней части", function()
    local obj = server(function()
      return 0, ""
    end)
    local fd, system = package.loaded["snacks.picker.source.files"], vim.system
    local glob
    package.loaded["snacks.picker.source.files"] = {
      get_fd = function()
        return "fd", {}
      end,
    }
    vim.system = function(args)
      glob = args[#args - 1]
    end
    local ok, err = pcall(obj.file, { fargs = { "db.dbo.[my table]" } })
    package.loaded["snacks.picker.source.files"], vim.system = fd, system
    assert(ok, err)
    eq("my table_*.sql", glob)
  end)
end)

describe("пока шёл sqlcmd, пользователь ушёл", function()
  it("ответ K не отбирает фокус", function()
    local answer
    vim.wait(100) -- ответы прошлых тестов, ещё стоящие в очереди
    local obj = setup(function(on_done)
      answer = on_done
      return {}
    end)
    obj.define({ fargs = { "dbo.x" } })
    vim.cmd("vsplit")
    local other = vim.api.nvim_get_current_win()
    answer(0, "create procedure dbo.x", false)
    vim.wait(200, function()
      return #vim.api.nvim_tabpage_list_wins(0) == 3
    end)
    eq(3, #vim.api.nvim_tabpage_list_wins(0))
    eq(other, vim.api.nvim_get_current_win())
  end)
end)
