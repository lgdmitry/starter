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
