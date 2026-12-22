-- Дополнение (mssql.complete): сервер спрашивают без подвисания, молчащий — не чаще раза в
-- минуту. Здесь настоящий sql.query с подменённым vim.system: ответ приходит, когда его
-- отдаст тест.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq
local fx = require("fixtures")

local FILE = fx.ROOT .. "/ics_ua97/a_PRC.sql"

---Буфер файла, дополнение и очередь неотвеченных запросов к серверу.
---@param body fun(env: table) env.pending — колбэки vim.system, env.type() — набрать букву
local function with_server(o, body)
  vim.cmd("silent! only")
  vim.cmd("silent! %bwipeout!")
  vim.cmd("silent edit! " .. vim.fn.fnameescape(o.file or FILE))
  local sql = t.fresh()
  local real_query = sql.query
  local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
  sql.query = real_query
  sql.auth_args = function()
    return {}, {}
  end
  local env = { pending = {}, log = log, buf = vim.api.nvim_get_current_buf() }
  local system, executable = vim.system, vim.fn.executable
  vim.system = function(_, _, on_exit)
    env.pending[#env.pending + 1] = on_exit or false
    return {
      wait = function()
        return { code = 1, stdout = "синхронное ожидание", stderr = "" }
      end,
    }
  end
  vim.fn.executable = function()
    return 1
  end
  require("mssql.complete").setup()
  vim.bo.filetype = "sql"
  function env.type()
    vim.cmd("doautocmd TextChangedI")
  end
  ---Ответить на старейший запрос и дать ему дойти.
  function env.reply(code)
    local on_exit = assert(table.remove(env.pending, 1), "запроса не было")
    on_exit({ code = code, stdout = code == 0 and "ics_ua97\nicsMaster\n" or "timeout", stderr = "" })
    vim.wait(50)
  end
  local ok, err = pcall(body, env)
  vim.system, vim.fn.executable = system, executable
  assert(ok, type(err) == "table" and err.msg or err)
end

---Постоянный запрос: подключение и база записаны в нём самом.
local function as_query()
  vim.b.sqlquery = "file"
  vim.b.sqlctx = { file = "", conn = "dgsql_dev", db = "ics_ua97" }
end

describe("дополнение", function()
  it("набор не ждёт сервер, b:db — после ответа", function()
    with_server({}, function(env)
      env.type()
      eq(1, #env.pending)
      t.truthy(env.pending[1], "без :wait()")
      eq(nil, vim.b.db)
      env.type()
      eq(1, #env.pending, "пока ждём — второй раз не спрашиваем")
      env.reply(0)
      eq("sqlserver://dgsql/ics_ua97", vim.b.db)
      eq("dgsql_dev", vim.b.sqltarget.conn)
    end)
  end)
  it("запрос: b:db ставится, только когда сервер ответил", function()
    with_server({}, function(env)
      as_query()
      env.type()
      eq(nil, vim.b.db)
      env.reply(0)
      eq("sqlserver://dgsql/ics_ua97", vim.b.db)
    end)
  end)
  for _, kind in ipairs({ "файл", "запрос" }) do
    it(
      kind .. ": сервер молчит — без уведомления, снова не раньше минуты",
      function()
        with_server({}, function(env)
          if kind == "запрос" then
            as_query()
          end
          env.type()
          env.reply(1)
          eq(nil, vim.b.db)
          eq({}, env.log.notes)
          env.type()
          eq(0, #env.pending)
          local left = vim.b.sqlcomplete_tried - vim.uv.hrtime() / 1e6
          t.truthy(left > 50000 and left <= 60000, "минута: " .. left)
          vim.b.sqlcomplete_tried = 0 -- минута прошла
          require("mssql.target").failure_ttl = 0
          require("mssql.target").setup()
          vim.cmd("SqlCacheClear")
          env.log.notes = {}
          env.type()
          env.reply(0)
          t.truthy(vim.b.db, "со второго раза")
        end)
      end
    )
  end
  it("пока ждали, b:db поставили — не перетираем", function()
    with_server({}, function(env)
      env.type()
      vim.b.db = "sqlserver://other/db"
      env.reply(0)
      eq("sqlserver://other/db", vim.b.db)
    end)
  end)
  it("пока ждали, буфер стёрли — тихо", function()
    with_server({}, function(env)
      env.type()
      vim.cmd("enew!")
      vim.api.nvim_buf_delete(env.buf, { force = true })
      vim.v.errmsg = ""
      env.reply(0)
      eq("", vim.v.errmsg)
      eq(nil, vim.b.db)
    end)
  end)
end)
