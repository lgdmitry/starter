-- Как зовётся sqlcmd: флаги, кодировки, URL (mssql.conn).

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

describe("args", function()
  local sql = t.fresh()
  local path = "C:/tmp/q.sql"
  local native = sql.native_path(path)

  -- снимок наборов флагов для каждого места вызова: набор неочевидный, а менять его
  -- случайно, заодно с рефакторингом, нельзя
  it(":SqlDef — одно значение без обрезки", function()
    eq({ "-b", "-f", "i:65001", "-y", "0", "-Q", "Q" }, sql.args({ query = "Q", trunc = 0 }))
  end)
  it(":SqlEnum", function()
    eq(
      { "-b", "-f", "i:65001", "-w", "8000", "-y", "50", "-Y", "50", "-Q", "Q" },
      sql.args({ query = "Q", width = 8000, trunc = 50 })
    )
  end)
  it(":SqlUsages — через файл", function()
    eq(
      { "-b", "-f", "i:65001", "-I", "-w", "8000", "-y", "128", "-Y", "128", "-i", native },
      sql.args({ input = path, width = 8000, trunc = 128 })
    )
  end)
  it(":SqlDeploy — stderr и своя кодировка", function()
    eq(
      { "-b", "-f", "o:65001", "-I", "-r", "-i", native },
      sql.args({ input = path, codepage = "o:65001", stderr = true })
    )
  end)
  it("query — без лишнего", function()
    eq({ "-b", "-f", "i:65001", "-Q", "Q" }, sql.args({ query = "Q" }))
  end)
  it("путь для sqlcmd — в родном виде", function()
    eq(vim.fn.has("win32") == 1 and [[C:\tmp\q.sql]] or path, native)
  end)
end)

describe("with_database", function()
  local sql = t.fresh()
  it("подменяет базу и сохраняет параметры", function()
    eq(
      "sqlserver://u@host/icsMaster?trustServerCertificate=true",
      sql.with_database("sqlserver://u@host/datagroup?trustServerCertificate=true", "icsMaster")
    )
  end)
  it("дописывает базу, если её не было", function()
    eq("sqlserver://host/db", sql.with_database("sqlserver://host", "db"))
  end)
end)

describe("read_file", function()
  local function read(bytes)
    local path = vim.fs.normalize(vim.fn.tempname())
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
    local text = t.fresh().read_file(path)
    os.remove(path)
    return text
  end

  it("utf-16 — в utf-8 и без BOM", function()
    eq("я\r\n", read("\255\254\79\4\13\0\10\0"))
    eq("я\r\n", read("\254\255\4\79\0\13\0\10"))
  end)
  it("utf-32 и utf-8 — как есть", function()
    eq("\255\254\0\0s\0\0\0", read("\255\254\0\0s\0\0\0"))
    eq("\239\187\191я", read("\239\187\191я"))
  end)
end)

describe("output_to_utf8", function()
  local sql = t.fresh()
  it("utf-8 не трогает", function()
    eq("Привет", sql.output_to_utf8("Привет"))
  end)
  it("cp1251 перекодирует", function()
    eq("Привет", sql.output_to_utf8("\207\240\232\226\229\242"))
  end)
end)

describe("by_name", function()
  local sql = t.fresh()
  it("без учёта регистра", function()
    eq("Crocus_Dev", sql.by_name({ { name = "Crocus_Dev" } }, "crocus_dev").name)
  end)
end)

describe("run", function()
  ---run с подменённым sqlcmd: reply(on_done) решает, что «ответит» процесс.
  local function run(o, reply)
    local sql = t.fresh()
    local seen = {}
    sql.sqlcmd = function(conn, db, args, on_done)
      seen.args, seen.db = args, db
      local i = vim.tbl_contains(args, "-i") and args[#args]
      seen.input_existed = i and vim.uv.fs_stat(i) ~= nil
      seen.input = i
      return reply(on_done)
    end
    local got
    sql.run(vim.tbl_extend("force", { conn = { name = "c", url = "" }, db = "d" }, o), function(code, text)
      got = { code = code, text = text }
    end)
    vim.wait(200, function()
      return got ~= nil
    end)
    return got, seen
  end

  it("запрос через временный файл, файл потом удалён", function()
    local got, seen = run({ lines = { "select 'ё'" }, opts = { width = 8000, trunc = 50 } }, function(on_done)
      on_done(0, "ok", false)
      return {}
    end)
    eq({ code = 0, text = "ok" }, got)
    eq("d", seen.db)
    t.truthy(seen.input_existed, "файл был на месте, пока шёл sqlcmd")
    eq(nil, vim.uv.fs_stat(seen.input), "файл удалён")
    eq({ "-b", "-f", "i:65001", "-I", "-w", "8000", "-y", "50", "-Y", "50", "-i" }, vim.list_slice(seen.args, 1, 11))
  end)
  it("флаги без файла — как есть", function()
    local _, seen = run({ opts = { query = "Q", trunc = 0 } }, function(on_done)
      on_done(0, "", false)
      return {}
    end)
    eq({ "-b", "-f", "i:65001", "-y", "0", "-Q", "Q" }, seen.args)
  end)
  it("после отмены колбэк не зовётся", function()
    local got, seen = run({ lines = { "select 1" } }, function(on_done)
      on_done(1, "обрывок", true)
      return {}
    end)
    eq(nil, got)
    eq(nil, vim.uv.fs_stat(seen.input), "файл удалён и после отмены")
  end)
  it("sqlcmd не запустился — колбэка нет, файл удалён", function()
    local got, seen = run({ lines = { "select 1" } }, function()
      return nil
    end)
    eq(nil, got)
    eq(nil, vim.uv.fs_stat(seen.input))
  end)
end)

describe("select", function()
  local sql = t.fresh()
  local LIST = {
    { name = "dgsql_dev" },
    { name = "dgsql_test" },
    { name = "crocus_dev" },
    { name = "crocus_test" },
    { name = "esql_dev" },
    { name = "esql_test" },
  }
  local dgsql = t.repo({
    name = "dgsql",
    files = { ["Crocus/a_PRC.sql"] = "", ["ServiceControle/e_PRC.sql"] = "", ["ics_ua97/b_PRC.sql"] = "" },
  })
  local esql = t.repo({ name = "esql", files = { ["ics_ua97/c_PRC.sql"] = "" } })

  local function order(file)
    local names
    local select = vim.ui.select
    vim.ui.select = function(items, opts)
      names = vim.tbl_map(opts.format_item, items)
    end
    sql.select(LIST, "?", function() end, file)
    vim.ui.select = select
    return names
  end

  it("esql — первыми esql, остальные в прежнем порядке", function()
    eq(
      { "esql_dev", "esql_test", "dgsql_dev", "dgsql_test", "crocus_dev", "crocus_test" },
      order(esql .. "/ics_ua97/c_PRC.sql")
    )
  end)
  it("под Crocus/ и ServiceControle/ — crocus", function()
    eq("crocus_dev", order(dgsql .. "/Crocus/a_PRC.sql")[1])
    eq("crocus_dev", order(dgsql .. "/ServiceControle/e_PRC.sql")[1])
  end)
  it("иначе — dgsql", function()
    eq("dgsql_dev", order(dgsql .. "/ics_ua97/b_PRC.sql")[1])
  end)
  it("список не меняется", function()
    order(esql .. "/ics_ua97/c_PRC.sql")
    eq("dgsql_dev", LIST[1].name)
  end)
end)

---Подставной Snacks.notifier: что показывали и что прятали.
local function stub_notifier()
  local seen = { shown = 0, hidden = 0 }
  _G.Snacks = {
    notifier = {
      notify = function()
        seen.shown = seen.shown + 1
      end,
      hide = function()
        seen.hidden = seen.hidden + 1
      end,
    },
  }
  return seen
end

describe("progress", function()
  it(
    "отрисовка, вставшая в очередь до остановки, уведомление не возвращает",
    function()
      local sql = t.fresh()
      local snacks, new_timer, tick = Snacks, vim.uv.new_timer, nil
      local seen = stub_notifier()
      vim.uv.new_timer = function()
        return {
          start = function(_, _, _, cb)
            tick = cb
          end,
          stop = function() end,
          close = function() end,
        }
      end
      local stop = sql.progress("x")
      vim.uv.new_timer = new_timer
      tick() -- таймер сработал: draw в очереди
      stop()
      vim.v.errmsg = ""
      vim.wait(50)
      _G.Snacks = snacks
      eq({ shown = 1, hidden = 1 }, seen)
      eq("", vim.v.errmsg)
    end
  )
end)

describe("sqlcmd не запустился", function()
  local SECRET = "secret-user"

  ---M.sqlcmd, у которого падает разбор URL (broken = "auth") или сам vim.system.
  local function launch(broken)
    local sql = t.fresh()
    local notes = {}
    sql.ensure = function()
      return true
    end
    sql.notify = function(msg, level)
      notes[#notes + 1] = { msg = msg, level = level }
    end
    sql.auth_args = function()
      if broken == "auth" then
        error("bad url " .. SECRET)
      end
      return { "-S", "h", "-U", SECRET }, {}
    end
    local system = vim.system
    vim.system = function()
      error("ENOENT: no such file or directory")
    end
    local snacks = Snacks
    local seen = stub_notifier()
    local ok, err = pcall(sql.run, { conn = { name = "c", url = "" }, db = "d", progress = "идёт" }, function()
      error("колбэка быть не должно")
    end)
    local direct_ok, direct = pcall(sql.sqlcmd, { name = "c", url = "" }, "d", {}, function() end)
    vim.system, _G.Snacks = system, snacks
    eq(true, ok, tostring(err))
    eq(true, direct_ok, tostring(direct))
    eq(nil, direct)
    eq(1, seen.hidden, "индикатор погашен")
    eq(2, #notes, "по одному уведомлению на запуск")
    for _, n in ipairs(notes) do
      eq(vim.log.levels.ERROR, n.level)
      eq(nil, n.msg:find(SECRET, 1, true), n.msg)
    end
  end

  it(
    "vim.system бросил исключение — уведомление и nil, индикатор погашен",
    function()
      launch("system")
    end
  )
  it("то же, когда не разобрался URL", function()
    launch("auth")
  end)
end)

describe("query", function()
  ---M.query с подменённым запуском: system — то, что делает vim.system(...):wait().
  local function query(system)
    local sql = t.fresh()
    sql.ensure = function()
      return true
    end
    sql.auth_args = function()
      return { "-S", "h" }, {}
    end
    local real, executable = vim.system, vim.fn.executable
    vim.fn.executable = function()
      return 1
    end
    vim.system = function()
      local res = system()
      return {
        wait = function()
          return res
        end,
      }
    end
    local ok, rows, err = pcall(sql.query, { name = "c", url = "" }, "d", "select 1")
    vim.system, vim.fn.executable = real, executable
    assert(ok, rows)
    return rows, err
  end

  it("ответ — строки без ошибки", function()
    local rows, err = query(function()
      return { code = 0, stdout = "a\r\nb\r\n(2 rows affected)\r\n", stderr = "" }
    end)
    eq({ "a", "b" }, rows)
    eq(nil, err)
  end)
  it("ошибка — первая содержательная строка вывода", function()
    local rows, err = query(function()
      return { code = 1, stdout = "\r\nMsg 4060, Level 11, State 1\r\nCannot open database\r\n", stderr = "" }
    end)
    eq({}, rows)
    eq("Cannot open database", err)
  end)
  it("пустой вывод — код возврата", function()
    local _, err = query(function()
      return { code = 7, stdout = "", stderr = "" }
    end)
    eq("sqlcmd вернул 7", err)
  end)
  it("sqlcmd не запустился — причина, а не исключение", function()
    local rows, err = query(function()
      error("ENOENT: no such file or directory")
    end)
    eq({}, rows)
    eq("sqlcmd не запустился (ENOENT)", err)
  end)
end)

describe("async", function()
  it("query внутри не ждёт, а продолжается из callback", function()
    local sql = t.fresh()
    sql.auth_args = function()
      return {}, {}
    end
    local system, executable, on_exit = vim.system, vim.fn.executable, nil
    vim.fn.executable = function()
      return 1
    end
    vim.system = function(_, _, cb)
      on_exit = cb
      return {}
    end
    local got
    local ok, err = pcall(sql.async, function()
      got = sql.query({ name = "c", url = "" }, "d", "select 1")
    end)
    vim.system, vim.fn.executable = system, executable
    assert(ok, err)
    eq(nil, got, "ещё ждёт")
    on_exit({ code = 0, stdout = "x\n", stderr = "" })
    vim.wait(100, function()
      return got ~= nil
    end)
    eq({ "x" }, got)
  end)
end)

---auth_args с подменённым разбором URL (dadbod под -u NONE не загружен).
local function auth(parsed)
  local resolve, parse = rawget(vim.fn, "db#resolve"), rawget(vim.fn, "db#url#parse")
  vim.fn["db#resolve"] = function(url)
    return url
  end
  vim.fn["db#url#parse"] = function()
    return vim.deepcopy(parsed)
  end
  local out = { pcall(t.fresh().auth_args, "sqlserver://x") }
  rawset(vim.fn, "db#resolve", resolve)
  rawset(vim.fn, "db#url#parse", parse)
  assert(out[1], out[2])
  return out[2], out[3], out[4]
end

describe("auth_args", function()
  it("порт из URL — в -S через запятую", function()
    eq({ "-S", "h,1444", "-E" }, (auth({ host = "h", port = "1444" })))
  end)
  it("без порта — один хост", function()
    eq({ "-S", "h", "-E" }, (auth({ host = "h" })))
  end)
end)

describe("логин без пароля", function()
  local NOPASS = "нет пароля"

  ---Модуль с разбором URL «логин есть, пароля нет» и счётчиком запусков.
  local function nopass(fn)
    local sql = t.fresh()
    local notes, started = {}, 0
    sql.ensure = function()
      return true
    end
    sql.notify = function(msg, level)
      notes[#notes + 1] = { msg = msg, level = level }
    end
    local resolve, parse = rawget(vim.fn, "db#resolve"), rawget(vim.fn, "db#url#parse")
    local system, executable = vim.system, vim.fn.executable
    vim.fn["db#resolve"] = function(url)
      return url
    end
    vim.fn["db#url#parse"] = function()
      return { host = "h", user = "secret-user" }
    end
    vim.fn.executable = function()
      return 1
    end
    vim.system = function()
      started = started + 1
      return {
        wait = function()
          return { code = 0, stdout = "", stderr = "" }
        end,
      }
    end
    local out = { pcall(fn, sql) }
    vim.system, vim.fn.executable = system, executable
    rawset(vim.fn, "db#resolve", resolve)
    rawset(vim.fn, "db#url#parse", parse)
    assert(out[1], out[2])
    eq(0, started, "sqlcmd не запускался")
    return notes, out[2], out[3]
  end

  it("sqlcmd не запускается: ошибка без логина и nil", function()
    local notes, proc = nopass(function(sql)
      return sql.sqlcmd({ name = "c", url = "u" }, "d", {}, function() end)
    end)
    eq(nil, proc)
    eq(1, #notes)
    eq(vim.log.levels.ERROR, notes[1].level)
    t.truthy(notes[1].msg:find(NOPASS, 1, true), notes[1].msg)
    eq(nil, notes[1].msg:find("secret", 1, true))
  end)
  it("служебный запрос — пусто и причина", function()
    local _, rows, err = nopass(function(sql)
      return sql.query({ name = "c", url = "u" }, "d", "select 1")
    end)
    eq({}, rows)
    t.truthy(err and err:find(NOPASS, 1, true), tostring(err))
  end)
  it("без логина (-E) причины нет", function()
    local args, _, why = auth({ host = "h" })
    eq("-E", args[#args])
    eq(nil, why)
  end)
end)

describe("output_to_utf8: повреждённый utf-8", function()
  local sql = t.fresh()
  local function cp(s)
    return vim.iconv(s, "utf-8", "cp1251")
  end
  it("один битый байт не портит всю кириллицу", function()
    eq("Привет\239\191\189 мир\nда\n", sql.output_to_utf8("Привет\255 мир\nда\n"))
  end)
  it("украинский cp1251 со строкой из одного «Ні»", function()
    local text = "Привіт, як справи\nНі\n"
    eq(text, sql.output_to_utf8(cp(text)))
  end)
  it("stdout в utf-8 вместе со stderr в cp1251", function()
    local out = "Привет, это ответ сервера\n"
    eq(out .. "Ошибка входа\n", sql.output_to_utf8(out .. cp("Ошибка входа\n")))
  end)
end)

describe("отмена служебного запроса", function()
  it(":SqlCancel прерывает запрос внутри async", function()
    local sql = t.fresh()
    sql.auth_args = function()
      return {}, {}
    end
    local system, executable, on_exit, killed = vim.system, vim.fn.executable, nil, false
    vim.fn.executable = function()
      return 1
    end
    vim.system = function(_, _, cb)
      on_exit = cb
      return {
        kill = function()
          killed = true
        end,
      }
    end
    local rows, err
    local ok, fail = pcall(sql.async, function()
      rows, err = sql.query({ name = "c", url = "" }, "d", "select 1")
    end)
    vim.system, vim.fn.executable = system, executable
    assert(ok, fail)
    eq({ "c/d (служебный запрос)" }, sql.cancel())
    eq(true, killed)
    on_exit({ code = 1, stdout = "обрывок\n", stderr = "" })
    vim.wait(100, function()
      return rows ~= nil
    end)
    eq({}, rows)
    eq("запрос отменён", err)
    eq({}, sql.cancel(), "в списке не остался")
  end)
end)
