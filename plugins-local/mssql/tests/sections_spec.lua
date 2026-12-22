-- Строка `-- sqlquery:`, секции и :SqlRun (mssql.sections), в том числе по выделению.

local t = require("helpers")
local F = require("fixtures")
local describe, it, eq = t.describe, t.it, t.eq

local FILE = F.FILE
local answer = F.answer
local setup_all = F.setup
local sec, exp
local function setup()
  local q, log, s, e = setup_all()
  sec, exp = s, e
  return q, log
end

describe("строка подключения", function()
  it("туда и обратно, путь старых файлов пропускается", function()
    setup()
    local ctx = { conn = "dgsql_dev", db = "ics_ua97", file = "" }
    eq("-- sqlquery: dgsql_dev/ics_ua97", sec.header({ conn = "dgsql_dev", db = "ics_ua97", file = "C:/x.sql" }))
    eq(ctx, sec.parse_header(sec.header(ctx)))
    eq(ctx, sec.parse_header("-- sqlquery: dgsql_dev/ics_ua97 C:/repo/a b/x.sql"))
    eq({ conn = "c", db = "d", file = "" }, sec.parse_header("--sqlquery: c/d"))
    eq(nil, sec.parse_header("select 1"))
  end)
end)

describe(":SqlRun по секциям", function()
  local BUF = {
    "-- sqlquery: dgsql_dev/datagroup",
    "select 1",
    "",
    "-- sqlquery: dgsql_test/datagroup",
    "select 2",
    "",
  }

  it(
    "заголовки режут диапазон, начало диапазона берёт заголовок выше",
    function()
      setup()
      local function shape(list)
        return vim.tbl_map(function(s)
          return { s.ctx and s.ctx.conn, s.line, s.lines }
        end, list)
      end
      eq(
        { { "dgsql_dev", 1, { "select 1", "" } }, { "dgsql_test", 4, { "select 2", "" } } },
        shape(sec.sections(BUF, 1, 6))
      )
      eq(
        { { "dgsql_test", 4, { "select 2" } } },
        shape(sec.sections(BUF, 5, 5)),
        "середина второй секции"
      )
      eq(
        { { "dgsql_test", 4, { "select 2" } } },
        shape(sec.sections(BUF, 3, 5)),
        "пустой хвост первой выкинут"
      )
      eq(
        { { nil, 0, { "select 0" } }, { "dgsql_dev", 2, { "select 1" } } },
        shape(sec.sections({ "select 0", "-- sqlquery: dgsql_dev/datagroup", "select 1" }, 1, 3)),
        "текст до первого заголовка"
      )
    end
  )

  local function stub_run()
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs, shown = {}, nil
    sql.run = function(o, cb)
      runs[#runs + 1] = { o.conn.name .. "/" .. o.db, o.lines }
      cb(0, "n\n" .. #runs .. "\n\n")
    end
    require("mssql.win").show = function(o)
      shown = o
    end
    return runs, function()
      return shown
    end
  end

  it(
    "каждая секция — на своём подключении, ответы одним окном",
    function()
      setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, BUF)
      local runs, shown = stub_run()
      sec.run({ range = 0, bang = false })
      eq({ { "dgsql_dev/datagroup", { "select 1", "" } }, { "dgsql_test/datagroup", { "select 2", "" } } }, runs)
      eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", shown().text)
      eq({ conn = "dgsql_dev", db = "datagroup" }, { conn = shown().ctx.conn, db = shown().ctx.db })
      vim.cmd("silent edit!")
    end
  )

  it(
    "неизвестное подключение — не выполняется ничего; с ! заголовки не в счёт",
    function()
      setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, BUF)
      vim.api.nvim_buf_set_lines(0, 3, 4, false, { "-- sqlquery: nope/datagroup" })
      local runs = stub_run()
      sec.run({ range = 0, bang = false })
      eq({}, runs)
      answer({ "crocus_dev", "Crocus" })
      sec.run({ range = 0, bang = true })
      eq(1, #runs)
      eq("crocus_dev/Crocus", runs[1][1])
      vim.cmd("silent edit!")
    end
  )

  it(
    "файл без заголовков ниже первой строки — как раньше, одним запросом",
    function()
      setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "select 1", "select 2" })
      local runs = stub_run()
      sec.run({ range = 0, bang = false })
      eq({ { "dgsql_dev/ics_ua97", { "select 1", "select 2" } } }, runs)
      vim.cmd("silent edit!")
    end
  )
end)

describe("несколько BOM перед заголовком", function()
  local BOM = "\239\187\191"

  local function run(lines)
    setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs = {}
    sql.run = function(o, cb)
      runs[#runs + 1] = o.conn.name .. "/" .. o.db
      cb(0, "n\n1\n")
    end
    require("mssql.win").show = function() end
    sec.run({ range = 0, bang = false })
    vim.cmd("silent edit!")
    return runs
  end

  for count = 2, 3 do
    it((":SqlRun идёт на подключение из заголовка, BOM — %d"):format(count), function()
      eq({ "dgsql_test/datagroup" }, run({ BOM:rep(count) .. "-- sqlquery: dgsql_test/datagroup", "select 1" }))
    end)
  end

  it("заголовок с BOM в середине файла начинает секцию", function()
    for count = 1, 2 do
      local header = BOM:rep(count) .. "-- sqlquery: dgsql_test/datagroup"
      eq(
        { "dgsql_dev/datagroup", "dgsql_test/datagroup" },
        run({ "-- sqlquery: dgsql_dev/datagroup", "select 1", header, "select 2" }),
        "BOM — " .. count
      )
    end
  end)
end)

describe("заголовок внутри комментария или литерала", function()
  local DEV = "-- sqlquery: dgsql_dev/datagroup"
  local TEST = "-- sqlquery: dgsql_test/datagroup"
  local COMMENTED = { DEV, "select 1", "/*", TEST, "delete from t", "go", "*/", "select 2" }

  ---Транспорт и окно ответа подменены; возвращает запуски { куда, строки }.
  local function stub()
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs = {}
    sql.run = function(o, cb)
      runs[#runs + 1] = { o.conn.name .. "/" .. o.db, o.lines }
      cb(0, "n\n1\n")
    end
    require("mssql.win").show = function() end
    return runs
  end

  local function run(lines, opts)
    setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local runs = stub()
    sec.run(vim.tbl_extend("force", { range = 0, bang = false }, opts or {}))
    vim.cmd("silent edit!")
    return runs
  end

  it(":SqlRun: закомментированная секция — не секция", function()
    eq({ { "dgsql_dev/datagroup", COMMENTED } }, run(COMMENTED))
  end)

  it(":SqlExport — тоже", function()
    setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, COMMENTED)
    local runs = stub()
    exp.export({ range = 0, args = vim.fs.normalize(vim.fn.tempname()) .. "/c.txt", bang = false })
    eq({ { "dgsql_dev/datagroup", vim.list_extend({ "SET NOCOUNT ON;" }, COMMENTED) } }, runs)
    vim.cmd("silent! %bwipeout!")
  end)

  for label, body in pairs({
    ["вложенный комментарий"] = { "/* a", "/* b */", TEST, "*/" },
    ["литерал на несколько строк"] = { "select '", TEST, "it''s", TEST, "'" },
    ["литерал N'…'"] = { "select N'a", TEST, "'" },
    ["имя в скобках"] = { "select 1 as [a", TEST, "]" },
    ["имя в кавычках"] = { 'select 1 as "a', TEST, '"' },
    ["комментарий не закрыт"] = { "/*", TEST, "delete from t" },
    ["литерал не закрыт"] = { "select 'a", TEST, "delete from t" },
  }) do
    it(label, function()
      local lines = vim.list_extend({ DEV }, body)
      eq({ { "dgsql_dev/datagroup", lines } }, run(lines))
    end)
  end

  it(
    "после закрытия комментария и литерала заголовок настоящий",
    function()
      for _, body in ipairs({
        { "/*", "-- sqlquery: nope/x", "*/", TEST },
        { "select '", "-- sqlquery: nope/x", "'", TEST },
        { "/* a */ -- /*", TEST },
        { "select '/*'", TEST },
      }) do
        local lines = vim.list_extend({ DEV }, body)
        lines[#lines + 1] = "select 2"
        local runs = run(lines)
        eq({ "dgsql_dev/datagroup", "dgsql_test/datagroup" }, { runs[1][1], runs[2][1] }, body[1])
        eq({ "select 2" }, runs[2][2], body[1])
      end
    end
  )

  it(
    "выделение внутри комментария идёт на настоящий заголовок выше",
    function()
      local lines = { DEV, "select 1", TEST, "/*", "-- sqlquery: nope/x", "select 3", "*/" }
      eq({ { "dgsql_test/datagroup", { "select 3" } } }, run(lines, { range = 2, line1 = 6, line2 = 6 }))
    end
  )

  it(
    "закомментированный заголовок режется по выделению, как текст",
    function()
      eq(
        { { "dgsql_dev/datagroup", { "sqlquery" } } },
        run(COMMENTED, { range = 2, line1 = 4, line2 = 4, region = { "sqlquery" } })
      )
    end
  )

  it("без заголовков ниже первой строки файл не разбирается", function()
    local token = require("sqlkit.token")
    local tokenize, calls = token.tokenize, 0
    token.tokenize = function(...)
      calls = calls + 1
      return tokenize(...)
    end
    run({ DEV, "/* sqlquery: */", "select 1" })
    eq(0, calls, "один заголовок первой строкой")
    run({ "select 1", "select 2" })
    eq(0, calls, "без заголовков")
    run({ DEV, "select 1", TEST, "select 2" })
    token.tokenize = tokenize
    t.truthy(calls > 0, "с заголовком ниже — разбирается")
  end)

  it(
    "разбирается только до последней строки, похожей на заголовок",
    function()
      local token = require("sqlkit.token")
      local tokenize, seen = token.tokenize, nil
      token.tokenize = function(text, ...)
        seen = text
        return tokenize(text, ...)
      end
      setup()
      eq(3, sec.section_below({ DEV, "select 1", TEST, "select 2", "select 3" }))
      token.tokenize = tokenize
      eq(table.concat({ DEV, "select 1", TEST }, "\n"), seen)
    end
  )

  it(
    "NUL в строке (в буфере он приходит как \\n) не сдвигает номера",
    function()
      setup()
      eq(5, sec.section_below({ DEV, "/*", "a\nb\nc", "*/", TEST }))
    end
  )
end)

describe("выделение", function()
  local LINE = "delete dbo.Orders /* */ select 1 as x"
  local BUF = {
    "-- sqlquery: dgsql_dev/datagroup",
    "select 1 as a",
    "",
    "-- sqlquery: dgsql_test/datagroup",
    LINE,
    "select 2 as b",
    "select 3 as c",
  }

  ---Выделить клавишами keys и нажать lhs; возвращает запуски { куда, строки }.
  local function visual(lines, keys, lhs)
    setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs = {}
    sql.run = function(o, cb)
      local body = vim.list_slice(o.lines)
      if body[1] == "SET NOCOUNT ON;" then
        table.remove(body, 1)
      end
      runs[#runs + 1] = { o.conn.name .. "/" .. o.db, body }
      cb(0, "n\n1\n")
    end
    require("mssql.win").show = function() end
    local out = vim.fs.normalize(vim.fn.tempname()) .. "/sel.txt"
    local input = vim.ui.input
    vim.ui.input = function(_, cb)
      cb(out)
    end
    local leader = vim.g.mapleader or "\\"
    local press = lhs:gsub("<leader>", leader)
    vim.api.nvim_feedkeys(vim.keycode(keys .. press), "xt", false)
    vim.ui.input = input
    local mode = vim.fn.mode()
    vim.cmd("silent! edit!")
    return runs, mode
  end

  for _, lhs in ipairs({ "<leader>dx", "<F5>", "<leader>do", "<leader>dO" }) do
    describe(lhs, function()
      local dest = lhs == "<leader>dO" and "crocus_dev/Crocus" or nil
      local function check(keys, conn, expected)
        if dest then
          answer({ "crocus_dev", "Crocus" })
        end
        local runs, mode = visual(BUF, keys, lhs)
        eq("n", mode)
        eq({ { dest or conn, expected } }, runs)
      end
      it("v внутри строки — только выделенное", function()
        check("5G0f/fsv$h", "dgsql_test/datagroup", { "select 1 as x" })
      end)
      it("v через несколько строк", function()
        check("5G0f/fsvj0fa", "dgsql_test/datagroup", { "select 1 as x", "select 2 a" })
      end)
      it("<C-v> — прямоугольник", function()
        check("6G0<C-v>j5l", "dgsql_test/datagroup", { "select", "select" })
      end)
      it("V — строки целиком", function()
        check("6GVj", "dgsql_test/datagroup", { "select 2 as b", "select 3 as c" })
      end)
      it("выделение снизу вверх", function()
        check("7G05lvk0", "dgsql_test/datagroup", { "select 2 as b", "select" })
      end)
      it("внутри второй секции — на её подключение", function()
        check("6G0ve", "dgsql_test/datagroup", { "select" })
      end)
    end)
  end

  it("<C-v> с $ — каждая строка до конца, а не до курсора", function()
    local runs = visual({ "delete from t", "delete from t where id = 1" }, "2G0<C-v>k$", "<leader>dx")
    eq({ "delete from t", "delete from t where id = 1" }, runs[1][2])
    runs = visual({ "select 1", "select 2 as much_longer", "select 3" }, "1G0<C-v>2j$", "<leader>dx")
    eq({ "select 1", "select 2 as much_longer", "select 3" }, runs[1][2])
  end)

  it("<C-v> с $ не с первой колонки — то же, что копирует y", function()
    ---Без пробелов в конце строк: на сервере они ничего не значат.
    local function rtrim(list)
      return vim.tbl_map(function(l)
        return (l:gsub("%s+$", ""))
      end, list)
    end
    for label, case in pairs({
      ["с третьей колонки"] = { { "xx select 1", "xx select 2 as longer" }, "1G03l<C-v>j$" },
      ["строка короче левого края"] = {
        { "xxxxxxxx select 1", "ab", "xxxxxxxx select 3 as longer" },
        "1G09l<C-v>2j$",
      },
      ["табы и кириллица слева"] = {
        { "\tпривет select 1", "\tпривет select 22 as longer", "        привет select 3" },
        "1G0fs<C-v>2j$",
      },
      ["таб разрезан краем блока"] = {
        { "abcd select 1", "\tselect 2 as longer" },
        "1G05l<C-v>j$",
      },
    }) do
      local lines, keys = case[1], case[2]
      setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.fn.setreg('"', "")
      -- report: иначе «block of 3 lines yanked» посреди вывода раннера
      local report = vim.o.report
      vim.o.report = 9999
      vim.api.nvim_feedkeys(vim.keycode(keys .. "y"), "xt", false)
      vim.o.report = report
      local yanked = vim.fn.getreg('"', 1, true)
      vim.cmd("silent! edit!")
      local runs = visual(lines, keys, "<leader>dx")
      t.truthy(runs[1], label .. ": ничего не выполнилось")
      eq(rtrim(yanked), rtrim(runs[1][2]), label)
    end
  end)

  it(
    "выделение с середины строки заголовка не меняет цель секции",
    function()
      local runs = visual(BUF, "4G0fqvj$", "<leader>dx")
      eq({ { "dgsql_test/datagroup", { LINE } } }, runs)
      runs = visual(BUF, "2G0v4G0fd", "<leader>dx")
      local header = "-- sqlquery: dgsql_test/datagroup"
      eq(
        { { "dgsql_dev/datagroup", { "select 1 as a", "", header } } },
        runs,
        "остаток заголовка — целым комментарием"
      )
    end
  )

  it("метки '< и '> остаются для построчных команд", function()
    local q = setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, BUF)
    local sql = require("mssql.conn")
    sql.ensure = function()
      return true
    end
    local runs = {}
    sql.run = function(o, cb)
      runs[#runs + 1] = o.lines
      cb(0, "n\n1\n")
    end
    require("mssql.win").show = function() end
    local leader = vim.g.mapleader or "\\"
    vim.api.nvim_feedkeys(vim.keycode("5G0f/fsv$h" .. leader .. "dx"), "xt", false)
    eq({ 5, 6 }, { vim.api.nvim_buf_get_mark(0, "<")[1] + 0, vim.api.nvim_buf_get_mark(0, ">")[1] + 1 })
    eq("select 1 as x", table.concat(runs[1], "\n"))
    vim.cmd("'<,'>SqlRun")
    eq({ LINE }, runs[2], ":'<,'>SqlRun — построчно")
    vim.cmd("5,6SqlRun")
    eq({ LINE, "select 2 as b" }, runs[3])
    vim.cmd("silent! edit!")
    t.truthy(q)
  end)
end)

describe("части запроса: различия :SqlRun, :SqlExport и пачки", function()
  local BUF = {
    "-- sqlquery: dgsql_dev/datagroup",
    "select 1",
    "-- sqlquery: dgsql_test/datagroup",
    "select 2",
  }

  ---Транспорт, окно и все вопросы пользователю — в один журнал events: по нему видно
  ---порядок. codes[n] — код возврата n-го запуска.
  local function stub(codes)
    local _, log = setup()
    local sql = require("mssql.conn")
    local r = { log = log, runs = {}, shown = {}, events = {}, titles = {} }
    local function event(e)
      r.events[#r.events + 1] = e
    end
    sql.ensure = function()
      return true
    end
    sql.notify = function(msg, level, title)
      log.notes[#log.notes + 1] = { msg = msg, level = level }
      r.titles[#r.titles + 1] = title
    end
    sql.run = function(o, cb)
      r.runs[#r.runs + 1] = o
      event("run")
      cb((codes or {})[#r.runs] or 0, "n\n" .. #r.runs .. "\n\n")
    end
    local win = require("mssql.win")
    win.show = function(o)
      r.shown[#r.shown + 1] = o
    end
    local origin = win.origin
    win.origin = function()
      event("origin")
      return origin()
    end
    return r
  end

  ---ui.select и ui.input на время fn; choose(items, opts) — что выбрать (nil — отмена).
  local function with_ui(r, choose, fn)
    local select, input = vim.ui.select, vim.ui.input
    vim.ui.select = function(items, opts, cb)
      r.events[#r.events + 1] = "select " .. opts.prompt
      cb(choose(items, opts))
    end
    vim.ui.input = function(o, cb)
      r.events[#r.events + 1] = "input"
      cb(o.default)
    end
    local ok, err = pcall(fn)
    vim.ui.select, vim.ui.input = select, input
    assert(ok, type(err) == "table" and err.msg or err)
  end

  ---Выбор по именам по очереди.
  local function names(list)
    local i = 0
    return function(items, opts)
      i = i + 1
      for _, item in ipairs(items) do
        if (opts.format_item and opts.format_item(item) or item) == list[i] then
          return item
        end
      end
    end
  end

  local function cancel() end

  local function fill(lines)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  end

  local function out_path()
    return vim.fs.normalize(vim.fn.tempname()) .. "/p.txt"
  end

  local function errors(r)
    return vim.tbl_map(
      function(n)
        return n.msg
      end,
      vim.tbl_filter(function(n)
        return n.level == vim.log.levels.ERROR
      end, r.log.notes)
    )
  end

  it(":SqlRun: ошибка секции — сообщение, следующие выполняются", function()
    local r = stub({ 1 })
    fill(BUF)
    sec.run({ range = 0, bang = false })
    eq(2, #r.runs)
    eq({ "sqlcmd вернул 1 (dgsql_dev/datagroup)" }, errors(r))
    eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", r.shown[1].text)
    eq("запрос @ 2 секций", r.shown[1].title)
    eq(FILE, r.shown[1].ctx.file)
    eq({ "origin", "run", "run" }, r.events)
    eq({ width = 8000, trunc = sec.column_width }, r.runs[1].opts)
    eq("SqlQuery", r.runs[1].title)
    eq(
      "выполняется на dgsql_test/datagroup (2 из 2)… (<leader>dc — отменить)",
      r.runs[2].progress
    )
    eq({ "select 1" }, r.runs[1].lines)
    vim.cmd("silent edit!")
  end)

  it(":SqlRun: одна цель — голый ответ под conn/db", function()
    local r = stub({ 1 })
    fill({ "select 1" })
    sec.run({ range = 0, bang = false })
    eq("запрос @ dgsql_dev/ics_ua97", r.shown[1].title)
    eq("n\n1\n\n", r.shown[1].text)
    eq({ file = FILE, conn = "dgsql_dev", db = "ics_ua97" }, r.shown[1].ctx)
    eq({ "sqlcmd вернул 1 (dgsql_dev/ics_ua97)" }, errors(r))
    eq({ "origin", "run" }, r.events)
    eq({ width = 8000, trunc = sec.column_width }, r.runs[1].opts)
    eq("выполняется на dgsql_dev/ics_ua97… (<leader>dc — отменить)", r.runs[1].progress)
    eq("SqlQuery", r.runs[1].title)
    vim.cmd("silent edit!")
  end)

  it(
    ":SqlRun: от выделения осталась одна секция — всё равно секции",
    function()
      local r = stub()
      fill(BUF)
      sec.run({ range = 2, line1 = 4, line2 = 4, bang = false })
      eq("запрос @ 1 секций", r.shown[1].title)
      eq("-- sqlquery: dgsql_test/datagroup\nn\n1\n", r.shown[1].text)
      vim.cmd("silent edit!")
    end
  )

  it("отменённый выбор — ничего не выполняется", function()
    local r = stub()
    fill(BUF)
    local out = out_path()
    with_ui(r, cancel, function()
      sec.run({ range = 0, bang = true })
      exp.export({ range = 0, args = out, bang = true })
      exp.export_files({ FILE, F.ROOT .. "/Crocus/d_PRC.sql" }, { pick = true })
    end)
    eq({}, r.runs)
    eq({}, r.shown)
    eq(0, vim.fn.filereadable(out))
    -- пачка на отмене встаёт: у второго файла путь уже не спрашивают
    eq({ "select Запрос к:", "select Запрос к:", "input", "select Выгрузка с:" }, r.events)
    vim.cmd("silent edit!")
  end)

  it(":SqlExport: сначала путь, потом подключение", function()
    local r = stub({ 1 })
    fill({ "select 1" })
    with_ui(r, names({ "crocus_dev", "Crocus" }), function()
      exp.export({ range = 0, args = "", bang = true })
    end)
    eq({ "input", "select Запрос к:", "select База на crocus_dev:", "origin", "run" }, r.events)
    eq("выгрузка @ crocus_dev/Crocus", r.shown[1].title)
    eq("n\n1\n\n", r.shown[1].text)
    eq(FILE, r.shown[1].ctx.file)
    eq("SqlExport", r.runs[1].title)
    eq(exp.export_opts, r.runs[1].opts)
    eq("выгрузка с crocus_dev/Crocus… (<leader>dc — отменить)", r.runs[1].progress)
    vim.cmd("silent edit!")
  end)

  it(":SqlExport: origin — один, до первого запуска", function()
    local r = stub()
    fill(BUF)
    exp.export({ range = 0, args = out_path(), bang = false })
    eq({ "origin", "run", "run" }, r.events)
    vim.cmd("silent! %bwipeout!")
  end)

  it(
    "пачка с pick: спрашивается раз на всю пачку, заголовки не в счёт",
    function()
      local r = stub({ 0, 1 })
      local path = F.ROOT .. "/ics_ua97/many.sql"
      vim.fn.writefile(BUF, path)
      with_ui(r, names({ "crocus_dev", "Crocus" }), function()
        exp.export_files({ FILE, path }, { pick = true })
      end)
      eq({
        "input",
        "select Выгрузка с:",
        "select База на crocus_dev:",
        "origin",
        "run",
        "input",
        "origin",
        "run",
      }, r.events)
      eq(
        { "crocus_dev/Crocus", "crocus_dev/Crocus" },
        vim.tbl_map(function(o)
          return o.conn.name .. "/" .. o.db
        end, r.runs)
      )
      eq(vim.list_extend({ "SET NOCOUNT ON;" }, BUF), r.runs[2].lines)
      -- окно ошибки привязано к выгружаемому файлу, а не к тому, откуда звали
      eq(path, r.shown[1].ctx.file)
      os.remove(path)
      os.remove(F.ROOT .. "/ics_ua97/a_PRC.txt")
    end
  )

  it("пачка: отмена выбора говорит от имени SqlExport", function()
    local r = stub()
    with_ui(r, cancel, function()
      exp.export_files({ FILE }, { pick = true })
    end)
    eq("отменено", r.log.notes[#r.log.notes].msg)
    eq("SqlExport", r.titles[#r.titles])
  end)
end)
