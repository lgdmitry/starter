-- Выгрузка ответа в файл: :SqlExport, :SqlSave и пачка из пикера (mssql.export).

local t = require("helpers")
local F = require("fixtures")
local describe, it, eq = t.describe, t.it, t.eq

local FILE = F.FILE
local answer = F.answer
local read = F.read
local setup_all = F.setup
local sec, exp
local function setup()
  local q, log, s, e = setup_all()
  sec, exp = s, e
  return q, log
end

describe(":SqlExport", function()
  it(
    "по умолчанию — рядом с файлом .txt, у буфера без файла — в каталог",
    function()
      setup()
      eq("C:/r/.claude/scratchpad/1/01_data.txt", exp.export_path("C:/r/.claude/scratchpad/1/01_data.sql"))
      eq(vim.fs.normalize(vim.uv.cwd()) .. "/export.txt", exp.export_path("sql://запрос @ dgsql_dev/datagroup"))
      eq(vim.fs.normalize(vim.uv.cwd()) .. "/export.txt", exp.export_path(""))
    end
  )
  it("хвостовые пустые строки срезаются", function()
    setup()
    eq({ "n s", "- -" }, exp.export_text("n s\n- -\n\n"))
    eq({}, exp.export_text(""), "пустой ответ")
  end)
  it(
    "пишет ответ в файл с NOCOUNT впереди; при ошибке файл не трогает",
    function()
      local q = setup()
      q.open_file({ args = "", bang = false })
      vim.cmd("stopinsert")
      -- BOM, оставшийся в тексте первой строки, после SET NOCOUNT ломал запрос
      vim.api.nvim_buf_set_lines(
        0,
        0,
        1,
        false,
        { "\239\187\191\239\187\191" .. vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] }
      )
      vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1" })
      local sql = require("mssql.conn")
      local got
      sql.ensure = function()
        return true
      end
      sql.run = function(o, cb)
        got = o
        cb(0, "a\n-\n1\n")
      end
      local out = vim.fs.normalize(vim.fn.tempname()) .. "/d.txt"
      exp.export({ range = 0, args = out, bang = false })
      eq("SET NOCOUNT ON;", got.lines[1])
      eq(nil, got.lines[2]:find("\239\187\191", 1, true), "BOM")
      eq({ conn = "dgsql_dev", db = "ics_ua97" }, { conn = got.conn.name, db = got.db })
      eq({ width = 65535, trunc = 8000 }, got.opts)
      eq({ "a", "-", "1" }, read(out))
      sql.run = function(_, cb)
        cb(1, "Msg 102, Level 15")
      end
      vim.cmd("buffer #")
      exp.export({ range = 0, args = out, bang = false })
      eq({ "a", "-", "1" }, read(out), "после ошибки")
    end
  )
  it(
    "открывает файл ответа в текущем окне, повторная выгрузка — перечитывает его",
    function()
      setup()
      local sql = require("mssql.conn")
      sql.ensure = function()
        return true
      end
      local answer_text = "a\n1\n"
      sql.run = function(_, cb)
        cb(0, answer_text)
      end
      local out = vim.fs.normalize(vim.fn.tempname()) .. "/d.txt"
      exp.export({ range = 0, args = out, bang = false })
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
      eq(1, #vim.api.nvim_tabpage_list_wins(0), "без сплита")
      vim.cmd("buffer #")
      answer_text = "a\n2\n"
      exp.export({ range = 0, args = out, bang = false })
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
      eq(1, #vim.api.nvim_tabpage_list_wins(0), "без сплита")
      eq({ "a", "2" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    end
  )
  it(
    "без пути спрашивает его: <имя>.txt рядом, относительный — от папки файла, Esc — отмена",
    function()
      setup()
      local sql = require("mssql.conn")
      sql.ensure = function()
        return true
      end
      local runs = 0
      sql.run = function(_, cb)
        runs = runs + 1
        cb(0, "n\n1\n")
      end
      vim.cmd.edit(vim.fn.fnameescape(FILE))
      local answers = { "out/renamed.txt", nil }
      local asked = {}
      local input = vim.ui.input
      vim.ui.input = function(o, cb)
        asked[#asked + 1] = o.default
        cb(table.remove(answers, 1))
      end
      exp.export({ range = 0, args = "", bang = false })
      local out = F.ROOT .. "/ics_ua97/out/renamed.txt"
      eq(exp.export_path(FILE), asked[1])
      eq({ "n", "1" }, read(out))
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)), "открыт ответ")
      vim.cmd.edit(vim.fn.fnameescape(FILE))
      exp.export({ range = 0, args = "", bang = false })
      vim.ui.input = input
      eq(2, #asked)
      eq(1, runs, "Esc — без выполнения")
      vim.cmd("silent! bwipeout! " .. vim.fn.fnameescape(out))
      os.remove(out)
      vim.fn.delete(F.ROOT .. "/ics_ua97/out", "d")
    end
  )
  it(
    "пачка из пикера: каждый .sql — рядом, по правилам файла, без открытия",
    function()
      setup()
      local sql = require("mssql.conn")
      sql.ensure = function()
        return true
      end
      local runs = {}
      sql.run = function(o, cb)
        runs[#runs + 1] = o.conn.name .. "/" .. o.db
        cb(0, "n\n1\n")
      end
      local crocus = F.ROOT .. "/Crocus/d_PRC.sql"
      local wins = #vim.api.nvim_tabpage_list_wins(0)
      -- Enter без правок: путь по умолчанию (не зависит от stdin headless-nvim)
      local input = vim.ui.input
      vim.ui.input = function(o, cb)
        cb(o.default)
      end
      exp.export_files({ FILE, crocus, F.ROOT .. "/ics_ua97" })
      vim.ui.input = input
      eq({ "dgsql_dev/ics_ua97", "crocus_dev/Crocus" }, runs)
      eq({ "n", "1" }, read(F.ROOT .. "/ics_ua97/a_PRC.txt"))
      eq({ "n", "1" }, read(F.ROOT .. "/Crocus/d_PRC.txt"))
      eq(wins, #vim.api.nvim_tabpage_list_wins(0), "ничего не открыто")
      os.remove(F.ROOT .. "/ics_ua97/a_PRC.txt")
      os.remove(F.ROOT .. "/Crocus/d_PRC.txt")
    end
  )
  it(
    "пачка: путь спрашивается, относительный — от папки файла, пустой ввод — пропуск",
    function()
      setup()
      local sql = require("mssql.conn")
      sql.ensure = function()
        return true
      end
      local runs = {}
      sql.run = function(o, cb)
        runs[#runs + 1] = o.conn.name .. "/" .. o.db
        cb(0, "n\n1\n")
      end
      -- ответы по порядку: первый файл — относительное имя, второй — пусто (пропуск)
      local answers = { "out/renamed.txt", "" }
      local asked = {}
      local input = vim.ui.input
      vim.ui.input = function(o, cb)
        asked[#asked + 1] = o.default
        cb(table.remove(answers, 1))
      end
      local crocus = F.ROOT .. "/Crocus/d_PRC.sql"
      exp.export_files({ FILE, crocus })
      vim.ui.input = input
      eq({ "dgsql_dev/ics_ua97" }, runs)
      -- по умолчанию предлагается путь из export_path, относительный ввод — от папки файла
      eq(exp.export_path(FILE), asked[1])
      eq({ "n", "1" }, read(F.ROOT .. "/ics_ua97/out/renamed.txt"))
      eq(2, #asked, "путь спрошен у каждого файла")
      os.remove(F.ROOT .. "/ics_ua97/out/renamed.txt")
      vim.fn.delete(F.ROOT .. "/ics_ua97/out", "d")
    end
  )
end)

describe(":SqlSave", function()
  it(
    "сохраняет буфер ответа в файл рядом с источником, относительный ввод — от его папки",
    function()
      setup()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(buf)
      vim.bo[buf].buftype = "nofile"
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "2", "", "" })
      vim.b[buf].sqlctx = { file = FILE, conn = "dgsql_dev", db = "ics_ua97" }
      local input = vim.ui.input
      local asked
      vim.ui.input = function(o, cb)
        asked = o.default
        cb("answer.txt")
      end
      exp.save_answer()
      vim.ui.input = input
      eq(exp.export_path(FILE), asked)
      eq({ "a", "2" }, read(vim.fs.dirname(FILE) .. "/answer.txt"))
      os.remove(vim.fs.dirname(FILE) .. "/answer.txt")
    end
  )
end)

describe("выгрузка по секциям", function()
  local BUF = {
    "-- sqlquery: dgsql_dev/datagroup",
    "select 1",
    "-- sqlquery: dgsql_test/datagroup",
    "select 2",
  }

  ---Подменить транспорт. fail_at / cancel_at — номер запуска, который упадёт / будет отменён.
  local function stub(fail_at, cancel_at)
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs, shown = {}, {}
    sql.run = function(o, cb)
      runs[#runs + 1] = { dest = o.conn.name .. "/" .. o.db, lines = o.lines, opts = o.opts }
      if #runs == cancel_at then
        return -- после :SqlCancel колбэк не зовётся
      end
      cb(#runs == fail_at and 1 or 0, "n\n" .. #runs .. "\n\n")
    end
    require("mssql.win").show = function(o)
      shown[#shown + 1] = o
    end
    return runs, shown
  end

  local function out_path()
    return vim.fs.normalize(vim.fn.tempname()) .. "/s.txt"
  end

  local function export(lines, opts)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local out = out_path()
    exp.export(vim.tbl_extend("force", { range = 0, args = out, bang = false }, opts or {}))
    return out
  end

  local function dests(runs)
    return vim.tbl_map(function(r)
      return r.dest
    end, runs)
  end

  it(
    "каждая — на своём подключении, ответы в одном файле под заголовками",
    function()
      setup()
      local runs = stub()
      local out = export(BUF)
      eq({ "dgsql_dev/datagroup", "dgsql_test/datagroup" }, dests(runs))
      eq({ "SET NOCOUNT ON;", "select 1" }, runs[1].lines)
      eq({ "SET NOCOUNT ON;", "select 2" }, runs[2].lines)
      eq({ exp.export_opts, exp.export_opts }, { runs[1].opts, runs[2].opts })
      eq({
        "-- sqlquery: dgsql_dev/datagroup",
        "n",
        "1",
        "",
        "-- sqlquery: dgsql_test/datagroup",
        "n",
        "2",
      }, read(out))
      vim.cmd("silent! %bwipeout!")
    end
  )

  it("текст до первого заголовка — туда, куда весь файл", function()
    setup()
    local runs = stub()
    export({ "\239\187\191select 0", "-- sqlquery: dgsql_test/datagroup", "select 2" })
    eq({ "dgsql_dev/ics_ua97", "dgsql_test/datagroup" }, dests(runs))
    eq({ "SET NOCOUNT ON;", "select 0" }, runs[1].lines)
    vim.cmd("silent! %bwipeout!")
  end)

  it("одна секция из выделенных строк — только её ответ", function()
    setup()
    local runs = stub()
    local out = export(BUF, { range = 2, line1 = 4, line2 = 4 })
    eq({ "dgsql_test/datagroup" }, dests(runs))
    eq({ "n", "1" }, read(out))
    vim.cmd("silent! %bwipeout!")
  end)

  it("неизвестное подключение — не выполняется ничего", function()
    local _, log = setup()
    local runs = stub()
    local out = export({ "select 0", "-- sqlquery: dgsql_dev/datagroup", "select 1", "-- sqlquery: nope/x", "y" })
    eq({}, runs)
    eq(0, vim.fn.filereadable(out))
    t.truthy(log.notes[#log.notes].msg:find("nope", 1, true), "сообщение")
    vim.cmd("silent! edit!")
  end)

  it(
    "ошибка секции — дальше не идём, файл не пишется, пришедшее в окне",
    function()
      setup()
      local runs, shown = stub(2)
      local lines = vim.list_extend(vim.list_slice(BUF), { "-- sqlquery: crocus_dev/Crocus", "select 3" })
      local out = export(lines)
      eq(2, #runs)
      eq(0, vim.fn.filereadable(out))
      eq(1, #shown)
      eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", shown[1].text)
      vim.cmd("silent! edit!")
    end
  )

  it("отмена — ничего не записано", function()
    setup()
    local runs = stub(nil, 2)
    local out = export(BUF)
    eq(2, #runs)
    eq(0, vim.fn.filereadable(out))
    vim.cmd("silent! edit!")
  end)

  it("с ! заголовки не в счёт", function()
    setup()
    local runs = stub()
    answer({ "crocus_dev", "Crocus" })
    local out = export(BUF, { bang = true })
    eq({ "crocus_dev/Crocus" }, dests(runs))
    eq(vim.list_extend({ "SET NOCOUNT ON;" }, BUF), runs[1].lines)
    eq({ "n", "1" }, read(out))
    vim.cmd("silent! %bwipeout!")
  end)

  describe("пачкой", function()
    local function batch(files, opts)
      local input = vim.ui.input
      vim.ui.input = function(o, cb)
        cb(o.default)
      end
      exp.export_files(files, opts)
      vim.ui.input = input
    end
    local function source(name, lines)
      local path = F.ROOT .. "/ics_ua97/" .. name .. ".sql"
      vim.fn.writefile(lines, path)
      return path, F.ROOT .. "/ics_ua97/" .. name .. ".txt"
    end

    it("секции каждого файла — на своих подключениях", function()
      setup()
      local runs = stub()
      local path, out = source("sec", BUF)
      local bare, bare_out = source("bare", { "select 0", "-- sqlquery: dgsql_test/datagroup", "select 2" })
      batch({ path, bare })
      eq({
        "dgsql_dev/datagroup",
        "dgsql_test/datagroup",
        "dgsql_dev/ics_ua97",
        "dgsql_test/datagroup",
      }, dests(runs))
      eq("-- sqlquery: dgsql_dev/datagroup", read(out)[1])
      eq("-- sqlquery: dgsql_dev/ics_ua97", read(bare_out)[1])
      os.remove(out)
      os.remove(bare_out)
    end)
    it(
      "неизвестное подключение — этот файл пропущен, остальные выгружены",
      function()
        local _, log = setup()
        local runs = stub()
        local bad, bad_out = source("bad", { "select 0", "-- sqlquery: nope/x", "y" })
        local ok, ok_out = source("ok", { "select 1" })
        batch({ bad, ok })
        eq({ "dgsql_dev/ics_ua97" }, dests(runs))
        eq(0, vim.fn.filereadable(bad_out))
        eq("не выгрузилось 1 из 2: bad.sql", log.notes[#log.notes].msg)
        os.remove(ok_out)
      end
    )
    it("с pick заголовки не в счёт", function()
      setup()
      local runs = stub()
      local path, out = source("picked", BUF)
      answer({ "crocus_dev", "Crocus" })
      batch({ path }, { pick = true })
      eq({ "crocus_dev/Crocus" }, dests(runs))
      os.remove(out)
    end)
  end)
end)

describe("ошибка записи выгрузки", function()
  local function stub()
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    sql.run = function(_, cb)
      cb(0, "n\n1\n")
    end
    local shown = {}
    require("mssql.win").show = function(o)
      shown[#shown + 1] = o
    end
    return shown
  end

  ---Путь, который записать нельзя: вместо папки — файл.
  local function blocked()
    local file = vim.fs.normalize(vim.fn.tempname())
    vim.fn.writefile({ "x" }, file)
    return file .. "/d.txt"
  end

  local function errors(log)
    return vim.tbl_filter(function(n)
      return n.level == vim.log.levels.ERROR
    end, log.notes)
  end

  it(":SqlExport — уведомление, ответ в окне", function()
    local _, log = setup()
    local shown = stub()
    exp.export({ range = 0, args = blocked(), bang = false })
    t.truthy(errors(log)[1].msg:find("^d%.txt не записан: E%d+:"), errors(log)[1].msg)
    eq("n\n1\n", shown[1] and shown[1].text)
  end)
  it("пачка идёт дальше, файл — в «не выгрузилось»", function()
    local _, log = setup()
    stub()
    local out = vim.fs.normalize(vim.fn.tempname()) .. "/ok.txt"
    local answers = { blocked(), out }
    local input = vim.ui.input
    vim.ui.input = function(_, cb)
      cb(table.remove(answers, 1))
    end
    local ok, err = pcall(exp.export_files, { FILE, F.ROOT .. "/Crocus/d_PRC.sql" })
    vim.ui.input = input
    assert(ok, err)
    eq({ "n", "1" }, read(out))
    eq("не выгрузилось 1 из 2: a_PRC.sql", log.notes[#log.notes].msg)
  end)
  it(":SqlSave — только уведомление", function()
    local _, log = setup()
    local path = blocked()
    local input = vim.ui.input
    vim.ui.input = function(_, cb)
      cb(path)
    end
    local ok, err = pcall(exp.save_answer)
    vim.ui.input = input
    assert(ok, err)
    t.truthy(errors(log)[1].msg:find("d.txt не записан", 1, true), errors(log)[1].msg)
  end)
end)

describe("путь выгрузки", function()
  it("у буфера .txt предлагается не он сам", function()
    setup()
    eq("C:/r/notes.export.txt", exp.export_path("C:/r/notes.txt"))
    eq("C:/r/notes.export.txt", exp.export_path("C:/r/notes.TXT"))
  end)
  it("~/ и ~\\ — полный путь, ~x — обычное имя", function()
    setup()
    -- домашняя папка — временная: настоящую спека не трогает
    local home = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(home, "p")
    local old = { vim.env.HOME, vim.env.USERPROFILE }
    vim.env.HOME, vim.env.USERPROFILE = home, home
    local input = vim.ui.input
    local ok, err = pcall(function()
      eq(home .. "/probe", vim.fs.normalize("~/probe"), "подмена домашней папки")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a" })
      vim.b.sqlctx = { file = FILE }
      for _, name in ipairs({ "~/a.txt", "~\\b.txt", "~c.txt" }) do
        vim.ui.input = function(_, cb)
          cb(name)
        end
        exp.save_answer()
      end
      eq(1, vim.fn.filereadable(home .. "/a.txt"))
      eq(1, vim.fn.filereadable(home .. "/b.txt"))
      eq(1, vim.fn.filereadable(vim.fs.dirname(FILE) .. "/~c.txt"))
    end)
    vim.ui.input = input
    vim.env.HOME, vim.env.USERPROFILE = old[1], old[2]
    os.remove(vim.fs.dirname(FILE) .. "/~c.txt")
    vim.cmd("silent edit!")
    assert(ok, type(err) == "table" and err.msg or err)
  end)
end)

describe("открытие файла выгрузки", function()
  ---Выгрузка, ответ на которую придёт по reply().
  local function start()
    setup()
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local pending
    sql.run = function(_, cb)
      pending = cb
    end
    local out = vim.fs.normalize(vim.fn.tempname()) .. "/d.txt"
    local function export()
      exp.export({ range = 0, args = out, bang = false })
    end
    return export, function(text)
      pending(0, text)
    end, out
  end

  it("ушедшего в другое окно не перетягивает", function()
    local export, reply, out = start()
    export()
    vim.cmd("vsplit | enew")
    local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    reply("a\n1\n")
    eq(win, vim.api.nvim_get_current_win())
    eq(buf, vim.api.nvim_get_current_buf())
    local opened = vim.fn.bufnr(out)
    t.truthy(opened > 0 and vim.bo[opened].buflisted, "файл в списке буферов")
    eq(-1, vim.fn.bufwinid(opened))
  end)

  ---writefile, после которого у файла всегда одно и то же время: так checktime не
  ---замечает переписанного с тем же размером.
  local function frozen(fn)
    local writefile = rawget(vim.fn, "writefile")
    local real = vim.fn.writefile
    vim.fn.writefile = function(lines, path, ...)
      local res = real(lines, path, ...)
      vim.uv.fs_utime(path, 1000000000, 1000000000)
      return res
    end
    local ok, err = pcall(fn)
    rawset(vim.fn, "writefile", writefile)
    assert(ok, type(err) == "table" and err.msg or err)
  end

  it(
    "перечитывает и переписанный в тот же момент, не уводя фокус",
    function()
      frozen(function()
        local export, reply, out = start()
        export()
        reply("a\n1\n")
        local opened = vim.api.nvim_get_current_buf()
        vim.cmd("buffer #")
        export()
        vim.cmd("vsplit | enew")
        local win = vim.api.nvim_get_current_win()
        reply("a\n2\n")
        eq(win, vim.api.nvim_get_current_win())
        eq({ "a", "2" }, t.lines(opened))
        eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(opened)))
      end)
    end
  )
  it("несохранённые правки в файле выгрузки не выбрасывает", function()
    frozen(function()
      local export, reply = start()
      export()
      reply("a\n1\n")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "моя правка" })
      local opened = vim.api.nvim_get_current_buf()
      vim.cmd("buffer #")
      export()
      reply("a\n2\n")
      eq({ "моя правка" }, t.lines(opened))
      vim.api.nvim_buf_call(opened, function()
        vim.cmd("silent edit!")
      end)
    end)
  end)
end)
