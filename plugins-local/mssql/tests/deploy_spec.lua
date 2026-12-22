-- Выкладка пачкой (mssql.deploy.deploy_files): куда уезжает каждый файл.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq
local fx = require("fixtures")

---deploy_files с подменённым sqlcmd; choose — что «выберут» в списке подключений.
local function deploy(files, opts, choose)
  vim.cmd("silent! only")
  vim.cmd("enew!")
  local sql = t.fresh()
  local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
  log.steps = {}
  sql.ensure = function()
    return true
  end
  sql.select = function(_, _, cb)
    cb(choose)
  end
  sql.sqlcmd = function(conn, db, args, on_done)
    log.steps[#log.steps + 1] = conn.name .. "/" .. db .. " " .. vim.fs.basename(args[#args])
    on_done(0, "ok", false)
    return {}
  end
  local paths = vim.tbl_map(function(f)
    return fx.ROOT .. "/" .. f
  end, files)
  require("mssql.deploy").deploy_files(paths, opts)
  vim.wait(200, function()
    local last = log.notes[#log.notes]
    return last and last.msg:find("^готово") ~= nil
  end)
  return log, log.notes[#log.notes].msg
end

describe("deploy_files", function()
  it("каждый файл — в свои базы, icsMaster — на оба сервера", function()
    local log, last = deploy({ "icsMaster/f_PRC.sql", "ics_ua97/a_PRC.sql" })
    eq({
      "dgsql_dev/icsMaster f_PRC.sql",
      "crocus_dev/icsMaster f_PRC.sql",
      "dgsql_dev/ics_ua97 a_PRC.sql",
    }, log.steps)
    eq("готово: файлов: 2 -> dgsql_dev, crocus_dev", last)
  end)
  it("подключение выбрано руками — только туда", function()
    local log = deploy({ "icsMaster/f_PRC.sql" }, { pick = true }, fx.conn("crocus_dev"))
    eq({ "crocus_dev/icsMaster f_PRC.sql" }, log.steps)
  end)
  it("хоть один файл без цели — не выкладывается ничего", function()
    local log, last = deploy({ "icsMaster/f_PRC.sql", "ics_ua97/a_PRC.sql" }, { pick = true }, fx.conn("crocus_dev"))
    eq({}, log.steps)
    t.truthy(last:find("^ничего не выложено:\na_PRC.sql: не определилась база"), last)
  end)
  it("выбранного подключения нет в .env файла", function()
    local log, last = deploy({ "icsMaster/f_PRC.sql" }, { pick = true }, { name = "zzz" })
    eq({}, log.steps)
    eq(
      "ничего не выложено:\nf_PRC.sql: нет подключения zzz: ни в lua/config/sqldbs.lua, ни в .env проекта",
      last
    )
  end)
  it("не .sql пропускается с предупреждением", function()
    local log = deploy({ "icsMaster/f_PRC.sql", "readme.md" })
    eq({ "dgsql_dev/icsMaster f_PRC.sql", "crocus_dev/icsMaster f_PRC.sql" }, log.steps)
    eq("не .sql, пропущено: readme.md", log.notes[1].msg)
  end)
  it("изменённый буфер сохраняется до выкладки", function()
    local path = fx.ROOT .. "/ics_ua97/bk/b_PRC.sql"
    vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "select 2" })
    local buf = vim.api.nvim_get_current_buf()
    local sql = t.fresh()
    t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    sql.ensure = function()
      return true
    end
    local seen
    sql.sqlcmd = function(_, _, _, on_done)
      seen = vim.fn.readfile(path)
      on_done(0, "", false)
      return {}
    end
    -- silent: иначе :write печатает «... written» посреди вывода раннера
    vim.cmd("silent lua require('mssql.deploy').deploy({ fargs = {} })")
    vim.wait(200, function()
      return seen ~= nil
    end)
    eq({ "select 2" }, seen)
    eq(false, vim.bo[buf].modified)
  end)
  it("постоянный запрос — в своё подключение", function()
    local path = vim.fs.normalize(vim.fn.tempname()) .. "/crocus_dev@ServiceControle.sql"
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ "-- sqlquery: crocus_dev/ServiceControle", "select 1" }, path)
    vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
    vim.b.sqlctx = { conn = "crocus_dev", db = "ServiceControle", file = "" }
    local sql = t.fresh()
    t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    sql.ensure = function()
      return true
    end
    sql.select = function()
      error("подключение спросили")
    end
    local seen
    sql.sqlcmd = function(conn, db, args, on_done)
      seen = conn.name .. "/" .. db .. " " .. vim.fs.basename(args[#args])
      on_done(0, "", false)
      return {}
    end
    require("mssql.deploy").deploy({ fargs = {} })
    vim.wait(200, function()
      return seen ~= nil
    end)
    eq("crocus_dev/ServiceControle crocus_dev@ServiceControle.sql", seen)
  end)
  it(
    "скрипт вне репозитория с целью первой строкой — без вопросов",
    function()
      local path = vim.fs.normalize(vim.fn.tempname()) .. "/scratch/fix.sql"
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      vim.fn.writefile({ "-- sqlquery: dgsql_dev/icsMaster", "select 1" }, path)
      vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
      local sql = t.fresh()
      t.stub_sql(sql, fx.SERVERS, fx.CONNS)
      sql.ensure = function()
        return true
      end
      sql.select = function()
        error("подключение спросили")
      end
      local seen = {}
      sql.sqlcmd = function(conn, db, args, on_done)
        seen[#seen + 1] = conn.name .. "/" .. db .. " " .. vim.fs.basename(args[#args])
        on_done(0, "", false)
        return {}
      end
      require("mssql.deploy").deploy({ fargs = {} })
      vim.wait(200, function()
        return #seen > 0
      end)
      eq({ "dgsql_dev/icsMaster fix.sql" }, seen, "icsMaster — только туда, без crocus")
    end
  )
end)

---:SqlDeploy в буфере path с подменённым sqlcmd; возвращает запуски и журнал.
local function deploy_buffer(path, lines, opts)
  vim.cmd("silent! only")
  vim.cmd("silent! %bwipeout!")
  vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  local buf = vim.api.nvim_get_current_buf()
  local sql = t.fresh()
  local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
  log.steps = {}
  sql.ensure = function()
    return true
  end
  sql.select = function(list, _, cb)
    cb(sql.by_name(list, "dgsql_dev"))
  end
  sql.sqlcmd = function(conn, db, _, on_done)
    log.steps[#log.steps + 1] = conn.name .. "/" .. db
    on_done(0, "", false)
    return {}
  end
  -- silent: иначе :write печатает «... written» посреди вывода раннера
  vim.g.sqltest_opts = opts or { fargs = {} }
  vim.cmd("silent lua require('mssql.deploy').deploy(vim.g.sqltest_opts)")
  vim.wait(100, function()
    return false
  end)
  return log, buf
end

describe("deploy: только .sql", function()
  for label, opts in pairs({
    ["без !"] = { fargs = {} },
    ["с !"] = { fargs = {}, bang = true },
    ["с подключением"] = { fargs = { "dgsql_dev", "datagroup" } },
  }) do
    it("не .sql не сохраняется и не выкладывается, " .. label, function()
      local path = fx.ROOT .. "/ics_ua97/notes.md"
      vim.fn.writefile({ "# старое" }, path)
      local log, buf = deploy_buffer(path, { "# новое" }, opts)
      eq({}, log.steps)
      eq(true, vim.bo[buf].modified, "буфер не сохранён")
      eq({ "# старое" }, vim.fn.readfile(path))
      local note = log.notes[#log.notes]
      eq(vim.log.levels.WARN, note.level)
      t.truthy(note.msg:find("notes.md", 1, true), note.msg)
      vim.cmd("silent edit!")
    end)
  end
  it("расширение без учёта регистра", function()
    local path = fx.ROOT .. "/ics_ua97/upper.SQL"
    vim.fn.writefile({ "select 1" }, path)
    local log = deploy_buffer(path, { "select 2" })
    eq({ "dgsql_dev/ics_ua97" }, log.steps)
  end)
end)

describe("кодировка входа", function()
  ---Значение -f, с которым уехал файл с такими байтами.
  local function codepage(bytes)
    local path = fx.ROOT .. "/ics_ua97/enc_PRC.sql"
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("enew!")
    local sql = t.fresh()
    t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    sql.ensure = function()
      return true
    end
    local seen = "не запускался"
    sql.sqlcmd = function(_, _, args, on_done)
      for i, a in ipairs(args) do
        if a == "-f" then
          seen = args[i + 1]
        end
      end
      on_done(0, "", false)
      return {}
    end
    require("mssql.deploy").deploy_files({ path })
    vim.wait(100, function()
      return false
    end)
    os.remove(path)
    return seen
  end

  it("utf-8 с BOM и без, чистый ascii и пустой файл — i:65001", function()
    eq("i:65001", codepage("\239\187\191select 'Привет'"))
    eq("i:65001", codepage("select 'Привіт, світ'"))
    eq("i:65001", codepage("select 1"))
    eq("i:65001", codepage(""))
  end)
  it("cp1251 — i:1251, даже если кириллица далеко от начала", function()
    eq("i:1251", codepage("select '\207\240\232\226\229\242'"))
    eq("i:1251", codepage(string.rep("-- x\n", 5000) .. "select '\192'"))
  end)
  it("utf-16 — o:65001, utf-32 не выкладывается", function()
    eq("o:65001", codepage("\255\254s\0e\0"))
    eq("o:65001", codepage("\254\255\0s\0e"))
    eq("не запускался", codepage("\255\254\0\0s\0\0\0"))
    eq("не запускался", codepage("\0\0\254\255\0\0\0s"))
  end)
end)

describe("остановка на ошибке", function()
  ---deploy_files, где запуск номер fail_at возвращает ошибку.
  local function deploy_failing(files, fail_at, cancel_at)
    vim.cmd("silent! only")
    vim.cmd("silent! %bwipeout!")
    vim.cmd("enew!")
    local sql = t.fresh()
    local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    log.steps = {}
    sql.ensure = function()
      return true
    end
    sql.sqlcmd = function(conn, db, args, on_done)
      log.steps[#log.steps + 1] = conn.name .. "/" .. db .. " " .. vim.fs.basename(args[#args])
      local n = #log.steps
      on_done(n == fail_at and 1 or 0, "out " .. n, n == cancel_at)
      return {}
    end
    require("mssql.deploy").deploy_files(vim.tbl_map(function(f)
      return fx.ROOT .. "/" .. f
    end, files))
    vim.wait(300, function()
      local last = log.notes[#log.notes]
      return last
        and (
          last.msg:find("^не выложилось")
          or last.msg:find("^готово")
          or last.msg:find("^прервано")
        )
    end)
    return log, log.notes[#log.notes]
  end

  it(
    "после упавшего файла следующие не запускаются и перечислены",
    function()
      local log, last = deploy_failing({ "ics_ua97/a_PRC.sql", "bk/saft/s_PRC.sql", "Crocus/d_PRC.sql" }, 1)
      eq({ "dgsql_dev/ics_ua97 a_PRC.sql" }, log.steps)
      eq(vim.log.levels.ERROR, last.level)
      eq(
        "не выложилось: a_PRC.sql / dgsql_dev/ics_ua97 (код 1)\n"
          .. "не дошло до: s_PRC.sql / dgsql_dev/datagroup, d_PRC.sql / crocus_dev/Crocus",
        last.msg
      )
    end
  )
  it("то же между базами и серверами одного файла", function()
    local log, last = deploy_failing({ "icsMaster/f_PRC.sql" }, 1)
    eq({ "dgsql_dev/icsMaster f_PRC.sql" }, log.steps)
    eq(
      "не выложилось: dgsql_dev/icsMaster (код 1)\nне дошло до: crocus_dev/icsMaster",
      last.msg
    )
    log, last = deploy_failing({ "ics_ua97/g_PRC.sql" }, 1)
    eq(1, #log.steps)
    eq("не выложилось: datagroup (код 1)\nне дошло до: ics_ua97", last.msg)
  end)
  it("упал последний шаг — перечислять нечего", function()
    local _, last = deploy_failing({ "ics_ua97/a_PRC.sql", "bk/saft/s_PRC.sql" }, 2)
    eq("не выложилось: s_PRC.sql / datagroup (код 1)", last.msg)
  end)
  it("отмена — как раньше", function()
    local log, last = deploy_failing({ "ics_ua97/a_PRC.sql", "bk/saft/s_PRC.sql" }, nil, 1)
    eq(1, #log.steps)
    t.truthy(last.msg:find("^прервано"), last.msg)
  end)
end)

describe("секции", function()
  local LINES = { "-- sqlquery: dgsql_dev/datagroup", "select 1", "-- sqlquery: dgsql_test/datagroup", "select 2" }

  local function source(name, lines)
    local path = fx.ROOT .. "/ics_ua97/" .. name
    vim.fn.writefile({ "select 0" }, path)
    return path, lines or LINES
  end

  it(
    "заголовок ниже первой строки — не выкладывается и не сохраняется",
    function()
      local path = source("sec_PRC.sql")
      local log, buf = deploy_buffer(path, LINES)
      eq({}, log.steps)
      eq(true, vim.bo[buf].modified)
      eq({ "select 0" }, vim.fn.readfile(path))
      local msg = log.notes[#log.notes].msg
      t.truthy(msg:find(":SqlRun", 1, true) and msg:find("sec_PRC.sql", 1, true), msg)
      vim.cmd("silent edit!")
    end
  )
  it("с ! и с названным подключением выкладывается", function()
    local path = source("sec_PRC.sql")
    local log = deploy_buffer(path, LINES, { fargs = {}, bang = true })
    eq(1, #log.steps)
    log = deploy_buffer(path, LINES, { fargs = { "dgsql_dev", "datagroup" } })
    eq({ "dgsql_dev/datagroup" }, log.steps)
  end)
  it("один заголовок первой строкой — как раньше", function()
    local path = source("one_PRC.sql")
    local log = deploy_buffer(path, { LINES[1], "select 1" })
    eq({ "dgsql_dev/datagroup" }, log.steps)
  end)

  ---deploy_files по двум файлам, второй — с секциями; pick — выбрать подключение.
  local function batch(pick, modified)
    vim.cmd("silent! %bwipeout!")
    local path = fx.ROOT .. "/ics_ua97/sec_PRC.sql"
    vim.fn.writefile(modified and { "select 0" } or LINES, path)
    local buf
    if modified then
      vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
      buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, LINES)
      vim.cmd("enew")
    end
    local sql = t.fresh()
    local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    log.steps = {}
    sql.ensure = function()
      return true
    end
    sql.select = function(list, _, cb)
      cb(sql.by_name(list, "dgsql_dev"))
    end
    sql.sqlcmd = function(conn, db, args, on_done)
      log.steps[#log.steps + 1] = conn.name .. "/" .. db .. " " .. vim.fs.basename(args[#args])
      on_done(0, "", false)
      return {}
    end
    require("mssql.deploy").deploy_files({ fx.ROOT .. "/ics_ua97/a_PRC.sql", path }, { pick = pick })
    vim.wait(100, function()
      return false
    end)
    return log, buf
  end

  it("в пачке такой файл не даёт выложить всю пачку", function()
    local log = batch(false)
    eq({}, log.steps)
    local msg = log.notes[#log.notes].msg
    t.truthy(msg:find("^ничего не выложено:\nsec_PRC.sql: ") and msg:find(":SqlRun", 1, true), msg)
  end)
  it(
    "несохранённый заголовок тоже виден, а буфер не сохраняется",
    function()
      local log, buf = batch(false, true)
      eq({}, log.steps)
      eq(true, vim.bo[buf].modified)
    end
  )
  it("с выбором подключения пачка выкладывается", function()
    local log = batch(true)
    eq(2, #log.steps)
  end)
end)

describe("секции в закрытом файле в UTF-16", function()
  for _, order in ipairs({ "le", "be" }) do
    it("не выкладываются, " .. order, function()
      vim.cmd("silent! %bwipeout!")
      local path = fx.ROOT .. "/ics_ua97/utf16_PRC.sql"
      local lines = { "-- sqlquery: dgsql_dev/datagroup", "select 1", "-- sqlquery: dgsql_test/datagroup", "select 2" }
      fx.write_utf16(path, lines, order)
      local log, last = deploy({ "ics_ua97/utf16_PRC.sql" })
      os.remove(path)
      eq({}, log.steps)
      t.truthy(last:find(":SqlRun", 1, true), last)
    end)
  end
end)

describe("несколько BOM в начале файла", function()
  local BOM = "\239\187\191"
  for count = 2, 3 do
    local head = BOM:rep(count) .. "-- sqlquery: dgsql_test/datagroup"

    it((":SqlDeploy идёт на подключение из заголовка, BOM — %d"):format(count), function()
      local path = fx.ROOT .. "/ics_ua97/bom_PRC.sql"
      vim.fn.writefile({ "select 0" }, path)
      local log = deploy_buffer(path, { head, "select 1" })
      eq({ "dgsql_test/datagroup" }, log.steps)
      vim.cmd("silent! %bwipeout!")
      os.remove(path)
    end)

    it((":SqlDeployFiles — тоже, BOM — %d"):format(count), function()
      vim.cmd("silent! %bwipeout!")
      local path = fx.ROOT .. "/ics_ua97/bom_PRC.sql"
      vim.fn.writefile({ head, "select 1" }, path)
      local log = deploy({ "ics_ua97/bom_PRC.sql" })
      eq({ "dgsql_test/datagroup bom_PRC.sql" }, log.steps)
      os.remove(path)
    end)
  end
end)

describe("заголовок внутри комментария", function()
  local DEV = "-- sqlquery: dgsql_dev/datagroup"
  local TEST = "-- sqlquery: dgsql_test/datagroup"
  local path = fx.ROOT .. "/ics_ua97/comment_PRC.sql"

  local function deploy_lines(lines)
    vim.fn.writefile({ "select 0" }, path)
    local log = deploy_buffer(path, lines)
    local note = log.notes[#log.notes]
    vim.cmd("silent! %bwipeout!")
    os.remove(path)
    return log.steps, note and note.msg
  end

  it("только в комментарии — :SqlDeploy не отказывает", function()
    local steps = deploy_lines({ DEV, "select 1", "/*", TEST, "*/" })
    eq({ "dgsql_dev/datagroup" }, steps)
  end)
  it("с настоящим ниже — отказывает и называет его строку", function()
    local steps, msg = deploy_lines({ DEV, "/*", TEST, "*/", "select 1", TEST, "select 2" })
    eq({}, steps)
    t.truthy(msg:find("в строке 6:", 1, true), msg)
  end)
  it(":SqlDeployFiles — по файлу с диска с CRLF", function()
    vim.cmd("silent! %bwipeout!")
    vim.fn.writefile({ DEV .. "\r", "/*\r", TEST .. "\r", "*/\r" }, path)
    local log = deploy({ "ics_ua97/comment_PRC.sql" })
    os.remove(path)
    eq({ "dgsql_dev/datagroup comment_PRC.sql" }, log.steps)
  end)
end)

describe("второй сервер не ответил", function()
  it("пачка не выкладывается, в причине — подсказка", function()
    local servers = vim.deepcopy(fx.SERVERS)
    servers.crocus.down = "timeout"
    local saved = fx.SERVERS
    fx.SERVERS = servers
    local ok, log, last = pcall(deploy, { "icsMaster/f_PRC.sql" })
    fx.SERVERS = saved
    assert(ok, log)
    eq({}, log.steps)
    t.truthy(last:find("crocus_dev не ответил: timeout", 1, true), last)
    t.truthy(last:find(":SqlDeploy <подключение>", 1, true), last)
  end)
end)

describe("дополнение :SqlDeploy", function()
  local function complete(line)
    return vim.fn.getcompletion(line, "cmdline")
  end

  local function setup()
    vim.cmd("silent! only")
    vim.cmd("enew!")
    local sql = t.fresh()
    t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    require("mssql.deploy").setup()
    return sql
  end

  it("первый аргумент — подключения, без учёта регистра", function()
    setup()
    eq({ "dgsql_dev", "dgsql_test" }, complete("SqlDeploy DG"))
    eq({ "crocus_dev" }, complete("SqlDeploy! cro"))
  end)
  it("второй — базы: спрашиваются в фоне и один раз", function()
    local sql = setup()
    local asked, waiting = 0, nil
    sql.query = function()
      asked = asked + 1
      waiting = coroutine.running()
      return coroutine.yield()
    end
    eq({}, complete("SqlDeploy dgsql_dev "))
    eq({}, complete("SqlDeploy dgsql_dev d"))
    eq(1, asked, "пока ответа нет, второго запроса нет")
    coroutine.resume(waiting, { "ics_ua97", "datagroup", "DEV_NEW" })
    eq({ "datagroup" }, complete("SqlDeploy dgsql_dev DATA"))
    eq({ "ics_ua97" }, complete("SqlDeploy! dgsql_dev ic"))
    eq({ "datagroup", "DEV_NEW", "ics_ua97" }, complete("SqlDeploy dgsql_dev "))
    eq({}, complete("SqlDeploy dgsql_dev datagroup "), "третий")
    eq({}, complete("SqlDeploy nope "), "неизвестное подключение")
    eq(1, asked)
  end)
end)

describe("sqlcmd не запустился посреди пачки", function()
  it("показывает выполненное и перечисляет, до чего не дошло", function()
    vim.cmd("silent! only")
    vim.cmd("silent! %bwipeout!")
    vim.cmd("enew!")
    local sql = t.fresh()
    local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    sql.ensure = function()
      return true
    end
    local runs = 0
    sql.sqlcmd = function(_, _, _, on_done)
      runs = runs + 1
      if runs == 2 then
        return nil
      end
      on_done(0, "out " .. runs, false)
      return {}
    end
    local shown
    require("mssql.win").show = function(o)
      shown = o
    end
    require("mssql.deploy").deploy_files({
      fx.ROOT .. "/icsMaster/f_PRC.sql",
      fx.ROOT .. "/ics_ua97/a_PRC.sql",
    })
    vim.wait(300, function()
      return shown ~= nil
    end)
    eq(2, runs)
    t.truthy(shown, "окно с выводом")
    eq("out 1", shown.lines[2])
    local note = log.notes[#log.notes]
    eq(vim.log.levels.ERROR, note.level)
    eq(
      "не выложилось: f_PRC.sql / crocus_dev/icsMaster (sqlcmd не запустился)\n"
        .. "не дошло до: a_PRC.sql / dgsql_dev/ics_ua97",
      note.msg
    )
  end)
end)

describe("вью и её INSTEAD OF триггеры", function()
  local DROP = "if object_id('dbo.tX') is not null drop view dbo.tX\ngo\ncreate view dbo.x as select 1 a"
  local TRG = "create trigger dbo.x_ins on dbo.x instead of insert as return"
  local root = t.repo({
    name = "views",
    conventions = { defaultServerEnvironment = "default" },
    environments = { { name = "default", server = "dgsql" } },
    files = {
      ["ics_ua97/x_VIW.sql"] = DROP,
      ["ics_ua97/y_viw.SQL"] = DROP,
      ["ics_ua97/trg/x_TRG.sql"] = TRG,
      ["ics_ua97/y_trg.SQL"] = TRG,
      -- не триггер вью ax: имя сверяется целиком
      ["ics_ua97/ax_VIW.sql"] = DROP,
      -- без DROP VIEW: alter триггеры не трогает, а в комментарии и строке — не код
      ["ics_ua97/alt_VIW.sql"] = "create or alter view dbo.alt as select 1 a",
      ["ics_ua97/alt_TRG.sql"] = TRG,
      ["ics_ua97/txt_VIW.sql"] = "-- drop view dbo.txt\nselect 'drop view' a",
      ["ics_ua97/txt_TRG.sql"] = TRG,
      -- AFTER-триггер, instead только в комментарии
      ["ics_ua97/aft_VIW.sql"] = DROP,
      ["ics_ua97/aft_TRG.sql"] = "-- instead\ncreate trigger dbo.aft_ins on dbo.aft after insert as return",
    },
  })
  vim.fn.delete(root .. "/.git", "rf")
  for _, args in ipairs({ { "init", "-q" }, { "add", "-A" } }) do
    local res = vim.system({ "git", "-C", root, "-c", "core.autocrlf=false", unpack(args) }):wait()
    assert(res.code == 0, res.stderr)
  end

  ---Выкладка files из repo; fail_at — запуск с ошибкой, no_start — sqlcmd не запустился.
  ---@return string? warning
  local function deploy_views(files, fail_at, no_start, repo)
    vim.cmd("silent! only")
    vim.cmd("silent! %bwipeout!")
    vim.cmd("enew!")
    local sql = t.fresh()
    local log = t.stub_sql(sql, fx.SERVERS, fx.CONNS)
    sql.ensure = function()
      return true
    end
    local runs = 0
    sql.sqlcmd = function(_, _, _, on_done)
      runs = runs + 1
      if runs == no_start then
        return nil
      end
      on_done(runs == fail_at and 1 or 0, "out", false)
      return {}
    end
    local window = require("mssql.win")
    window.show = function() end
    require("mssql.deploy").deploy_files(vim.tbl_map(function(f)
      return (repo or root) .. "/" .. f
    end, files))
    local finished = vim.wait(2000, function()
      return vim.iter(log.notes):any(function(n)
        return n.msg:find("^готово") ~= nil or n.msg:find("^не выложилось") ~= nil
      end)
    end)
    assert(finished, "выкладка не закончилась")
    for _, n in ipairs(log.notes) do
      if n.msg:find("INSTEAD OF", 1, true) then
        eq(vim.log.levels.WARN, n.level)
        return n.msg
      end
    end
  end

  local function warning(list)
    return "вместе с вью удалены её INSTEAD OF триггеры, выложите следом: "
      .. list
  end

  it("называет триггер из другой папки", function()
    eq(warning("ics_ua97/trg/x_TRG.sql"), deploy_views({ "ics_ua97/x_VIW.sql" }))
  end)
  it("несколько вью — один вызов git ls-files", function()
    local system, calls = vim.system, 0
    vim.system = function(cmd, ...)
      if vim.tbl_contains(cmd, "ls-files") then
        calls = calls + 1
      end
      return system(cmd, ...)
    end
    local ok, msg = pcall(deploy_views, { "ics_ua97/x_VIW.sql", "ics_ua97/y_viw.SQL" })
    vim.system = system
    assert(ok, msg)
    eq(warning("ics_ua97/trg/x_TRG.sql, ics_ua97/y_trg.SQL"), msg)
    eq(1, calls)
  end)
  it("без DROP VIEW, без INSTEAD и с чужим именем — молчит", function()
    for _, name in ipairs({ "alt", "txt", "aft", "ax" }) do
      eq(nil, deploy_views({ "ics_ua97/" .. name .. "_VIW.sql" }))
    end
  end)
  it(
    "триггер следом за вью не называет, выложенный раньше неё — называет",
    function()
      eq(nil, deploy_views({ "ics_ua97/x_VIW.sql", "ics_ua97/trg/x_TRG.sql" }))
      eq(warning("ics_ua97/trg/x_TRG.sql"), deploy_views({ "ics_ua97/trg/x_TRG.sql", "ics_ua97/x_VIW.sql" }))
    end
  )
  it("упавшая вью считается, не дошедшая — нет", function()
    local msg = deploy_views({ "ics_ua97/x_VIW.sql", "ics_ua97/y_viw.SQL" }, 1)
    eq(warning("ics_ua97/trg/x_TRG.sql"), msg)
  end)
  it("упавший триггер называет", function()
    local msg = deploy_views({ "ics_ua97/x_VIW.sql", "ics_ua97/trg/x_TRG.sql" }, 2)
    eq(warning("ics_ua97/trg/x_TRG.sql"), msg)
  end)
  it("sqlcmd не запустился — молчит", function()
    eq(nil, deploy_views({ "ics_ua97/x_VIW.sql" }, nil, 1))
  end)
  it("не git-репозиторий — молчит", function()
    local plain = t.repo({
      name = "nogit",
      conventions = { defaultServerEnvironment = "default" },
      environments = { { name = "default", server = "dgsql" } },
      files = { ["ics_ua97/x_VIW.sql"] = DROP, ["ics_ua97/x_TRG.sql"] = TRG },
    })
    eq(nil, deploy_views({ "ics_ua97/x_VIW.sql" }, nil, nil, plain))
  end)
end)
