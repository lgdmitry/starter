-- Запросы (mssql.query): файл запроса, привязка к подключению, наследование его новым
-- запросом и смена через :SqlConn.

local t = require("helpers")
local F = require("fixtures")
local describe, it, eq = t.describe, t.it, t.eq

local FILE = F.ROOT .. "/ics_ua97/a_PRC.sql"

---ui.select отвечает по очереди из answers (подключения — по имени).
local function answer(answers)
  local i = 0
  vim.ui.select = function(items, opts, cb)
    i = i + 1
    for _, item in ipairs(items) do
      local label = opts.format_item and opts.format_item(item) or item
      if label == answers[i] then
        return cb(item)
      end
    end
    error("нет варианта " .. tostring(answers[i]) .. " в " .. vim.inspect(items))
  end
end

local function setup()
  vim.cmd("silent! only")
  vim.cmd("silent! %bwipeout!")
  -- swap и сессии — свои, временные: чистка запросов смотрит и туда, а на этой машине
  -- там чужое
  local swap = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(swap, "p")
  vim.o.directory = swap .. "//"
  vim.cmd("silent edit! " .. vim.fn.fnameescape(FILE))
  local sql = t.fresh()
  local log = t.stub_sql(sql, F.SERVERS, F.CONNS)
  local q = require("mssql.query")
  q.dir = vim.fs.normalize(vim.fn.tempname()) .. "/sqlquery"
  q.session_dir = vim.fs.normalize(vim.fn.tempname()) .. "/sessions"
  q.setup()
  return q, log
end

local function read(path)
  return vim.fn.readfile(path)
end

describe("строка подключения", function()
  it("туда и обратно, путь старых файлов пропускается", function()
    local q = setup()
    local ctx = { conn = "dgsql_dev", db = "ics_ua97", file = "" }
    eq("-- sqlquery: dgsql_dev/ics_ua97", q.header({ conn = "dgsql_dev", db = "ics_ua97", file = "C:/x.sql" }))
    eq(ctx, q.parse_header(q.header(ctx)))
    eq(ctx, q.parse_header("-- sqlquery: dgsql_dev/ics_ua97 C:/repo/a b/x.sql"))
    eq({ conn = "c", db = "d", file = "" }, q.parse_header("--sqlquery: c/d"))
    eq(nil, q.parse_header("select 1"))
  end)
end)

describe("постоянный запрос", function()
  local AUTO = "dgsql_dev@ics_ua97"

  it(
    "имя — conn@db, строка подключения текущего файла, текущее окно",
    function()
      local q = setup()
      local win = vim.api.nvim_get_current_win()
      q.open_file({ args = "", bang = false })
      vim.cmd("stopinsert")
      local path = q.dir .. "/" .. AUTO .. ".sql"
      eq(path, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
      eq({ "-- sqlquery: dgsql_dev/ics_ua97", "" }, read(path))
      eq(win, vim.api.nvim_get_current_win())
      eq(1, #vim.api.nvim_tabpage_list_wins(0), "без сплита")
      eq("file", vim.b.sqlquery)
      eq({ conn = "dgsql_dev", db = "ics_ua97", file = "" }, vim.b.sqlctx)
      eq({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
    end
  )
  it("второй раз — новый файл, прежний остаётся", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1" })
    vim.cmd("silent write | silent edit " .. vim.fn.fnameescape(FILE))
    q.open_file({ args = "", bang = false })
    eq({ AUTO, AUTO .. "~2" }, q.names())
    eq({ "-- sqlquery: dgsql_dev/ics_ua97", "" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    eq({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
    q.open_file({ args = AUTO, bang = false })
    eq("select 1", vim.api.nvim_buf_get_lines(0, 1, 2, false)[1], "по имени — прежний")
  end)
  it("из постоянного — новый файл к той же паре", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    local first = vim.api.nvim_get_current_buf()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    t.truthy(vim.api.nvim_get_current_buf() ~= first, "другой буфер")
    eq(q.dir .. "/" .. AUTO .. "~2.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
    eq({ conn = "dgsql_dev", db = "ics_ua97", file = "" }, vim.b.sqlctx)
    q.open_file({ args = "", bang = false })
    eq(q.dir .. "/" .. AUTO .. "~3.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
  end)
  it(
    "закрытый открывается заново с новым номером — вкладка справа",
    function()
      local q = setup()
      q.open_file({ args = "", bang = false })
      vim.cmd("stopinsert")
      local old = vim.api.nvim_get_current_buf()
      vim.cmd("silent write | silent edit " .. vim.fn.fnameescape(FILE))
      vim.cmd("bdelete " .. old)
      q.open_file({ args = AUTO, bang = false })
      t.truthy(vim.api.nvim_get_current_buf() > vim.fn.bufnr(FILE), "номер больше, чем у файла")
      eq(0, vim.fn.bufexists(old), "старый стёрт")
      eq({ conn = "dgsql_dev", db = "ics_ua97", file = "" }, vim.b.sqlctx)
    end
  )
  it("q — назад к файлу в том же окне, запрос сохранён и закрыт", function()
    local q = setup()
    local main = vim.api.nvim_get_current_buf()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1" })
    vim.fn.maparg("q", "n", false, true).callback()
    eq(main, vim.api.nvim_get_current_buf())
    eq("select 1", read(q.dir .. "/" .. AUTO .. ".sql")[2])
    eq(0, vim.fn.buflisted(q.dir .. "/" .. AUTO .. ".sql"), "буфер запроса закрыт")
  end)
  it("q — автоматическому имени метка из запроса", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select * from dbo.[Orders] o", "join x on 1 = 1" })
    vim.fn.maparg("q", "n", false, true).callback()
    eq({ AUTO .. "~Orders" }, q.names(), "старого файла нет")
    eq("select * from dbo.[Orders] o", read(q.dir .. "/" .. AUTO .. "~Orders.sql")[2])
    -- второй с той же меткой — с номером, а повторный q имя не меняет
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1 from Orders" })
    vim.fn.maparg("q", "n", false, true).callback()
    eq({ AUTO .. "~Orders", AUTO .. "~Orders~2" }, q.names())
    q.open_file({ args = AUTO .. "~Orders~2", bang = false })
    vim.fn.maparg("q", "n", false, true).callback()
    eq({ AUTO .. "~Orders", AUTO .. "~Orders~2" }, q.names())
  end)
  it("q — названный руками не переименовывается", function()
    local q = setup()
    q.open_file({ args = "report", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select * from Orders" })
    vim.fn.maparg("q", "n", false, true).callback()
    eq({ "report" }, q.names())
  end)
  it("q — пустой стирается вместе с буфером", function()
    local q = setup()
    local main = vim.api.nvim_get_current_buf()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "", "  " })
    vim.fn.maparg("q", "n", false, true).callback()
    eq(main, vim.api.nvim_get_current_buf())
    eq({}, q.names())
    eq(0, vim.fn.bufexists(q.dir .. "/" .. AUTO .. ".sql"))
  end)
  it("метка: комментарий первой строкой, иначе первый объект", function()
    local q = setup()
    local h = "-- sqlquery: a/b"
    eq("остатки_заказов", q.slug({ h, "", "-- остатки заказов", "select * from t" }))
    eq("uspGetOrders", q.slug({ h, "exec dbo.uspGetOrders @id = 1" }))
    eq("tblItems", q.slug({ h, "update [dbo].[tblItems] set a = 1" }))
    eq("Orders", q.slug({ h, "select x into #t from (select 1) s", "join Orders o on 1 = 1" }))
    eq("Real", q.slug({ h, "/* from Fake */ select 'from Str' from Real" }))
    eq(nil, q.slug({ h, "select 1" }))
    eq(nil, q.slug({ h, "" }))
    eq(true, q.is_empty({ h, "", " " }))
    eq(false, q.is_empty({ h, "select 1" }))
  end)
  it(":SqlConn сохраняет метку", function()
    local q = setup()
    vim.fn.mkdir(q.dir, "p")
    vim.fn.writefile({ "-- sqlquery: dgsql_dev/ics_ua97", "select 1" }, q.dir .. "/" .. AUTO .. "~Orders~2.sql")
    q.open_file({ args = AUTO .. "~Orders~2", bang = false })
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    eq(q.dir .. "/crocus_dev@Crocus~Orders.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
  end)
  it(":SqlConn переписывает строку и переименовывает файл", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1" })
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    local path = q.dir .. "/crocus_dev@Crocus.sql"
    eq(path, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
    eq({ "-- sqlquery: crocus_dev/Crocus", "select 1" }, read(path))
    eq({ "crocus_dev@Crocus" }, q.names(), "старого файла нет")
    eq(0, vim.fn.bufexists(q.dir .. "/" .. AUTO .. ".sql"), "и буфера со старым именем")
    eq("Crocus", vim.b.sqlctx.db)
    eq(false, vim.bo.modified)
  end)
  it(":SqlConn снимает BOM и со строки подключения, и с текста", function()
    local q = setup()
    local BOM = "\239\187\191"
    q.open_file({ args = "report", bang = false })
    vim.cmd("stopinsert")
    for _, case in ipairs({
      { BOM .. BOM .. "-- sqlquery: dgsql_dev/ics_ua97", "select 1" },
      { BOM .. "select 1" },
    }) do
      vim.api.nvim_buf_set_lines(0, 0, -1, false, case)
      vim.b.sqltarget = "не трогать"
      answer({ "crocus_dev", "Crocus" })
      q.switch()
      eq({ "-- sqlquery: crocus_dev/Crocus", "select 1" }, t.lines(0))
      eq("не трогать", vim.b.sqltarget)
    end
  end)
  it(":SqlConn на занятую пару — суффикс ~2", function()
    local q = setup()
    vim.fn.mkdir(q.dir, "p")
    vim.fn.writefile({ "-- sqlquery: crocus_dev/Crocus" }, q.dir .. "/crocus_dev@Crocus.sql")
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    eq(q.dir .. "/crocus_dev@Crocus~2.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
  end)
  it("названный руками :SqlConn не переименовывает", function()
    local q = setup()
    q.open_file({ args = "report", bang = false })
    vim.cmd("stopinsert")
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    eq(q.dir .. "/report.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
    eq("-- sqlquery: crocus_dev/Crocus", read(q.dir .. "/report.sql")[1])
  end)
  it("из постоянного новый заводится к его подключению", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    answer({ "crocus_dev", "ServiceControle" })
    q.switch()
    vim.cmd("silent edit " .. vim.fn.fnameescape(q.dir .. "/crocus_dev@ServiceControle.sql"))
    q.open_file({ args = "q2", bang = false })
    vim.cmd("stopinsert")
    eq("-- sqlquery: crocus_dev/ServiceControle", read(q.dir .. "/q2.sql")[1])
  end)
  it("с ! спрашиваются подключение и база", function()
    local q = setup()
    answer({ "crocus_dev", "ServiceControle" })
    q.open_file({ args = "", bang = true })
    vim.cmd("stopinsert")
    eq(q.dir .. "/crocus_dev@ServiceControle.sql", vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
    eq({ conn = "crocus_dev", db = "ServiceControle", file = "" }, vim.b.sqlctx)
  end)
  it("с ! база по правилам файла — первой в списке", function()
    local q = setup()
    local offered
    answer({ "dgsql_dev", "ics_ua97" })
    local select = vim.ui.select
    vim.ui.select = function(items, opts, cb)
      if not opts.format_item then
        offered = items
      end
      return select(items, opts, cb)
    end
    q.open_file({ args = "", bang = true })
    eq("ics_ua97", offered[1])
    eq({ file = "", conn = "dgsql_dev", db = "ics_ua97" }, vim.b.sqlctx)
  end)
  it("существующий открывается со своим подключением", function()
    local q = setup()
    vim.fn.mkdir(q.dir, "p")
    vim.fn.writefile({ "-- sqlquery: dgsql_test/datagroup", "select 2" }, q.dir .. "/old.sql")
    q.open_file({ args = "old.sql", bang = false })
    eq({ conn = "dgsql_test", db = "datagroup", file = "" }, vim.b.sqlctx)
    -- в базу не ходим, пока запрос не начали править: из сессии он открывается на
    -- старте, когда пароли ещё не дочитаны (config.sqldbs)
    eq(nil, vim.b.db, "на открытии")
    require("mssql.complete").setup()
    vim.bo.filetype = "sql" -- под -u NONE детектора типов нет
    vim.cmd("doautocmd InsertEnter")
    eq(nil, vim.b.db, "на InsertEnter: в insert попадают и случайно")
    vim.cmd("doautocmd TextChangedI")
    eq("sqlserver://dgsqltest/datagroup", vim.b.db, "на первой правке")
  end)
  it("строку поправили руками — после :w привязка новая", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "-- sqlquery: crocus_dev/Crocus" })
    vim.cmd("silent write")
    eq({ conn = "crocus_dev", db = "Crocus", file = "" }, vim.b.sqlctx)
  end)
  it("клавиши буферные: <leader>dx, <leader>ds, q, <F5>", function()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    for _, lhs in ipairs({ "<leader>dx", "<leader>ds", "q", "<F5>" }) do
      eq(1, vim.fn.maparg(lhs, "n", false, true).buffer, lhs)
    end
    eq(1, vim.fn.maparg("<F5>", "i", false, true).buffer, "<F5> в insert")
  end)
  it("<F5>: в запросе — выполнить, в файле — выложить", function()
    local q = setup()
    require("mssql.deploy").setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    for _, mode in ipairs({ "n", "i" }) do
      eq("<Cmd>SqlRun<CR>", vim.fn.maparg("<F5>", mode), "запрос, " .. mode)
    end
    vim.cmd("enew!")
    for _, mode in ipairs({ "n", "i" }) do
      eq("<Cmd>SqlDeploy<CR>", vim.fn.maparg("<F5>", mode), "файл, " .. mode)
    end
  end)
  ---Файлы запросов names в q.dir; все, кроме fresh, — позавчерашние.
  local function queries(q, names, fresh)
    vim.fn.mkdir(q.dir, "p")
    local old = os.time() - 86400 * 2
    for _, name in ipairs(names) do
      local path = q.dir .. "/" .. name .. ".sql"
      vim.fn.writefile({ "-- sqlquery: dgsql_dev/datagroup" }, path)
      if name ~= fresh then
        vim.uv.fs_utime(path, old, old)
      end
    end
  end

  it(
    "prune: вчерашние автоматические стираются, сегодняшние, названные и открытые — нет",
    function()
      local q = setup()
      queries(q, {
        "dgsql_dev@datagroup",
        "dgsql_dev@datagroup~2",
        "dgsql_dev@datagroup~3",
        "DGSQL_DEV@datagroup~Orders~2",
        "my",
        "otchet@buh",
        "crocus_dev@Crocus",
      }, "crocus_dev@Crocus")
      vim.cmd("silent edit " .. vim.fn.fnameescape(q.dir .. "/dgsql_dev@datagroup~3.sql"))
      q.prune()
      eq({ "crocus_dev@Crocus", "dgsql_dev@datagroup~3", "my", "otchet@buh" }, q.names())
    end
  )
  it("prune: листнутый, но не загруженный (badd из сессии) — открыт", function()
    local q = setup()
    queries(q, { "dgsql_dev@datagroup", "dgsql_dev@datagroup~2" })
    local listed = q.dir .. "/dgsql_dev@datagroup.sql"
    vim.cmd("badd " .. vim.fn.fnameescape(listed))
    eq(0, vim.fn.bufloaded(listed))
    -- закрытый: ни листнутый, ни загруженный
    local closed = q.dir .. "/dgsql_dev@datagroup~2.sql"
    vim.cmd("badd " .. vim.fn.fnameescape(closed))
    vim.cmd("bdelete " .. vim.fn.bufnr(vim.fn.fnamemodify(closed, ":t")))
    q.prune()
    eq({ "dgsql_dev@datagroup" }, q.names())
  end)
  it(
    "prune: подключения читаются один раз и только ради кандидата",
    function()
      local q = setup()
      local sql = require("mssql.conn")
      local list, calls = sql.connections, 0
      sql.connections = function(...)
        calls = calls + 1
        return list(...)
      end
      queries(q, { "my", "dgsql_dev@datagroup" }, "dgsql_dev@datagroup")
      q.prune()
      eq(0, calls, "без кандидатов")
      queries(q, { "dgsql_dev@datagroup~2", "dgsql_dev@datagroup~3", "otchet@buh" })
      q.prune()
      eq(1, calls)
    end
  )
  it("setup: чистка только после VimEnter", function()
    local q = setup()
    queries(q, { "dgsql_dev@datagroup" })
    q.setup()
    eq({ "dgsql_dev@datagroup" }, q.names(), "в самом setup")
    if vim.v.vim_did_enter == 0 then
      vim.wait(50, function()
        return false
      end)
      eq({ "dgsql_dev@datagroup" }, q.names(), "до VimEnter")
      vim.api.nvim_exec_autocmds("VimEnter", {})
      eq({ "dgsql_dev@datagroup" }, q.names(), "в самом VimEnter — сессия ещё грузится")
    end
    vim.wait(200, function()
      return #q.names() == 0
    end)
    eq({}, q.names())
  end)
  ---Сессия другого проекта с такими строками.
  local function session(q, lines)
    vim.fn.mkdir(q.session_dir, "p")
    -- имя — как у persistence: путь проекта, где разделители заменены на %
    vim.fn.writefile(lines, q.session_dir .. "/C%%repo%%other.vim")
  end

  it("prune: запрос, открытый в сессии другого проекта, остаётся", function()
    local q = setup()
    local names = { "dgsql_dev@datagroup", "dgsql_dev@datagroup~2", "dgsql_dev@datagroup~Мои остатки #1 %x" }
    queries(q, names)
    -- строки badd пишет сам :mksession — с его ~, слешами и экранированием
    for _, name in ipairs({ names[1], names[3] }) do
      vim.cmd("badd " .. vim.fn.fnameescape(q.dir .. "/" .. name .. ".sql"))
    end
    vim.fn.mkdir(q.session_dir, "p")
    vim.cmd("mksession! " .. vim.fn.fnameescape(q.session_dir .. "/other.vim"))
    vim.cmd("silent! %bwipeout!")
    q.prune()
    eq({ names[1], names[3] }, q.names())
  end)
  it(
    "prune: имя в сессии сравнивается целиком и без учёта регистра",
    function()
      local q = setup()
      queries(q, { "dgsql_dev@datagroup", "dgsql_dev@datagroup~2", "dgsql_dev@datagroup~3" })
      session(q, {
        "badd +1 ~/nvim-data/sqlquery/xdgsql_dev@datagroup.sql",
        "badd +12 ~/nvim-data/sqlquery/DGSQL_DEV@DataGroup~2.sql",
        "edit ~/nvim-data/sqlquery/dgsql_dev@datagroup~3.sql.bak",
      })
      q.prune()
      eq({ "dgsql_dev@datagroup~2" }, q.names())
    end
  )

  ---Второй nvim с открытым файлом path и тем же каталогом swap; ждём, пока swap появится.
  local function other_nvim(path)
    local before = #vim.fn.swapfilelist()
    local job = vim.fn.jobstart({
      vim.v.progpath,
      "--headless",
      "--embed",
      "-u",
      "NONE",
      "-i",
      "NONE",
      "--cmd",
      "let &directory = " .. vim.fn.string(vim.o.directory),
      path,
    }, { rpc = true })
    t.truthy(job > 0, "nvim запустился")
    -- ответ на запрос приходит, когда файл из командной строки уже открыт
    vim.rpcrequest(job, "nvim_eval", "1")
    vim.wait(3000, function()
      return #vim.fn.swapfilelist() > before
    end)
    eq(before + 1, #vim.fn.swapfilelist(), "swap второго nvim")
    return job
  end

  it(
    "prune: открытый в другом запущенном nvim остаётся, после выхода — стирается",
    function()
      local q = setup()
      queries(q, { "dgsql_dev@datagroup", "dgsql_dev@datagroup~2" })
      local job = other_nvim(q.dir .. "/dgsql_dev@datagroup.sql")
      local ok, err = pcall(function()
        q.prune()
        eq({ "dgsql_dev@datagroup" }, q.names(), "пока открыт")
      end)
      vim.rpcnotify(job, "nvim_command", "qa!")
      vim.fn.jobwait({ job }, 3000)
      assert(ok, err)
      q.prune()
      eq({}, q.names(), "после выхода")
    end
  )
  it("prune: swap убитого nvim не защищает", function()
    local q = setup()
    queries(q, { "dgsql_dev@datagroup" })
    local job = other_nvim(q.dir .. "/dgsql_dev@datagroup.sql")
    vim.uv.kill(vim.fn.jobpid(job), "sigkill")
    vim.fn.jobwait({ job }, 3000)
    eq(1, #vim.fn.swapfilelist(), "swap остался")
    q.prune()
    eq({}, q.names())
  end)
  it(
    "prune: сессии и swap читаются раз за проход и только ради кандидата",
    function()
      local q = setup()
      session(q, { "badd +1 ~/x.sql" })
      local readfile, swapfilelist = vim.fn.readfile, vim.fn.swapfilelist
      local sessions, swaps = 0, 0
      vim.fn.readfile = function(path, ...)
        if path:find(q.session_dir, 1, true) then
          sessions = sessions + 1
        end
        return readfile(path, ...)
      end
      vim.fn.swapfilelist = function()
        swaps = swaps + 1
        return swapfilelist()
      end
      local ok, err = pcall(function()
        queries(q, { "my", "dgsql_dev@datagroup" }, "dgsql_dev@datagroup")
        q.prune()
        eq({ 0, 0 }, { sessions, swaps }, "без кандидатов")
        queries(q, { "dgsql_dev@datagroup~2", "dgsql_dev@datagroup~3" })
        q.prune()
        eq({ 1, 1 }, { sessions, swaps })
      end)
      vim.fn.readfile, vim.fn.swapfilelist = readfile, swapfilelist
      assert(ok, err)
    end
  )
  it("q — названный руками с @ не переименовывается", function()
    local q = setup()
    q.open_file({ args = "otchet@buh", bang = false })
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select * from Orders" })
    vim.fn.maparg("q", "n", false, true).callback()
    eq({ "otchet@buh" }, q.names())
  end)
end)

describe("файл из окна ответа", function()
  it(
    "постоянный запрос открывается не в окне ответа, а там, откуда в него пришли",
    function()
      local q = setup()
      local src = vim.api.nvim_get_current_win()
      require("mssql.win").show({
        kind = "query",
        title = "r",
        text = "1",
        bottom = true,
        ctx = { file = FILE, conn = "dgsql_dev", db = "ics_ua97" },
      })
      local answer_win = vim.api.nvim_get_current_win()
      q.open_file({ args = "", bang = false })
      eq(src, vim.api.nvim_get_current_win())
      eq(true, vim.b.sqlquery == "file")
      t.truthy(vim.b[vim.api.nvim_win_get_buf(answer_win)].sqlwin, "ответ на месте")
    end
  )
end)

describe(":SqlExport", function()
  it(
    "по умолчанию — рядом с файлом .txt, у буфера без файла — в каталог",
    function()
      local q = setup()
      eq("C:/r/.claude/scratchpad/1/01_data.txt", q.export_path("C:/r/.claude/scratchpad/1/01_data.sql"))
      eq(vim.fs.normalize(vim.uv.cwd()) .. "/export.txt", q.export_path("sql://запрос @ dgsql_dev/datagroup"))
      eq(vim.fs.normalize(vim.uv.cwd()) .. "/export.txt", q.export_path(""))
    end
  )
  it("хвостовые пустые строки срезаются", function()
    local q = setup()
    eq({ "n s", "- -" }, q.export_text("n s\n- -\n\n"))
    eq({}, q.export_text(""), "пустой ответ")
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
      q.export({ range = 0, args = out, bang = false })
      eq("SET NOCOUNT ON;", got.lines[1])
      eq(nil, got.lines[2]:find("\239\187\191", 1, true), "BOM")
      eq({ conn = "dgsql_dev", db = "ics_ua97" }, { conn = got.conn.name, db = got.db })
      eq({ width = 65535, trunc = 8000 }, got.opts)
      eq({ "a", "-", "1" }, read(out))
      sql.run = function(_, cb)
        cb(1, "Msg 102, Level 15")
      end
      vim.cmd("buffer #")
      q.export({ range = 0, args = out, bang = false })
      eq({ "a", "-", "1" }, read(out), "после ошибки")
    end
  )
  it(
    "открывает файл ответа в текущем окне, повторная выгрузка — перечитывает его",
    function()
      local q = setup()
      local sql = require("mssql.conn")
      sql.ensure = function()
        return true
      end
      local answer_text = "a\n1\n"
      sql.run = function(_, cb)
        cb(0, answer_text)
      end
      local out = vim.fs.normalize(vim.fn.tempname()) .. "/d.txt"
      q.export({ range = 0, args = out, bang = false })
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
      eq(1, #vim.api.nvim_tabpage_list_wins(0), "без сплита")
      vim.cmd("buffer #")
      answer_text = "a\n2\n"
      q.export({ range = 0, args = out, bang = false })
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
      eq(1, #vim.api.nvim_tabpage_list_wins(0), "без сплита")
      eq({ "a", "2" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    end
  )
  it(
    "без пути спрашивает его: <имя>.txt рядом, относительный — от папки файла, Esc — отмена",
    function()
      local q = setup()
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
      q.export({ range = 0, args = "", bang = false })
      local out = F.ROOT .. "/ics_ua97/out/renamed.txt"
      eq(q.export_path(FILE), asked[1])
      eq({ "n", "1" }, read(out))
      eq(out, vim.fs.normalize(vim.api.nvim_buf_get_name(0)), "открыт ответ")
      vim.cmd.edit(vim.fn.fnameescape(FILE))
      q.export({ range = 0, args = "", bang = false })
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
      local q = setup()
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
      q.export_files({ FILE, crocus, F.ROOT .. "/ics_ua97" })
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
      local q = setup()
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
      q.export_files({ FILE, crocus })
      vim.ui.input = input
      eq({ "dgsql_dev/ics_ua97" }, runs)
      -- по умолчанию предлагается путь из export_path, относительный ввод — от папки файла
      eq(q.export_path(FILE), asked[1])
      eq({ "n", "1" }, read(F.ROOT .. "/ics_ua97/out/renamed.txt"))
      eq(2, #asked, "путь спрошен у каждого файла")
      os.remove(F.ROOT .. "/ics_ua97/out/renamed.txt")
      vim.fn.delete(F.ROOT .. "/ics_ua97/out", "d")
    end
  )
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
      local q = setup()
      local function shape(list)
        return vim.tbl_map(function(s)
          return { s.ctx and s.ctx.conn, s.line, s.lines }
        end, list)
      end
      eq(
        { { "dgsql_dev", 1, { "select 1", "" } }, { "dgsql_test", 4, { "select 2", "" } } },
        shape(q.sections(BUF, 1, 6))
      )
      eq(
        { { "dgsql_test", 4, { "select 2" } } },
        shape(q.sections(BUF, 5, 5)),
        "середина второй секции"
      )
      eq(
        { { "dgsql_test", 4, { "select 2" } } },
        shape(q.sections(BUF, 3, 5)),
        "пустой хвост первой выкинут"
      )
      eq(
        { { nil, 0, { "select 0" } }, { "dgsql_dev", 2, { "select 1" } } },
        shape(q.sections({ "select 0", "-- sqlquery: dgsql_dev/datagroup", "select 1" }, 1, 3)),
        "текст до первого заголовка"
      )
    end
  )

  local function stub_run(q)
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
      local q = setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, BUF)
      local runs, shown = stub_run(q)
      q.run({ range = 0, bang = false })
      eq({ { "dgsql_dev/datagroup", { "select 1", "" } }, { "dgsql_test/datagroup", { "select 2", "" } } }, runs)
      eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", shown().text)
      eq({ conn = "dgsql_dev", db = "datagroup" }, { conn = shown().ctx.conn, db = shown().ctx.db })
      vim.cmd("silent edit!")
    end
  )

  it(
    "неизвестное подключение — не выполняется ничего; с ! заголовки не в счёт",
    function()
      local q = setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, BUF)
      vim.api.nvim_buf_set_lines(0, 3, 4, false, { "-- sqlquery: nope/datagroup" })
      local runs = stub_run(q)
      q.run({ range = 0, bang = false })
      eq({}, runs)
      answer({ "crocus_dev", "Crocus" })
      q.run({ range = 0, bang = true })
      eq(1, #runs)
      eq("crocus_dev/Crocus", runs[1][1])
      vim.cmd("silent edit!")
    end
  )

  it(
    "файл без заголовков ниже первой строки — как раньше, одним запросом",
    function()
      local q = setup()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "select 1", "select 2" })
      local runs = stub_run(q)
      q.run({ range = 0, bang = false })
      eq({ { "dgsql_dev/ics_ua97", { "select 1", "select 2" } } }, runs)
      vim.cmd("silent edit!")
    end
  )
end)

describe("несколько BOM перед заголовком", function()
  local BOM = "\239\187\191"

  local function run(lines)
    local q = setup()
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
    q.run({ range = 0, bang = false })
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
    local q = setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local runs = stub()
    q.run(vim.tbl_extend("force", { range = 0, bang = false }, opts or {}))
    vim.cmd("silent edit!")
    return runs
  end

  it(":SqlRun: закомментированная секция — не секция", function()
    eq({ { "dgsql_dev/datagroup", COMMENTED } }, run(COMMENTED))
  end)

  it(":SqlExport — тоже", function()
    local q = setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, COMMENTED)
    local runs = stub()
    q.export({ range = 0, args = vim.fs.normalize(vim.fn.tempname()) .. "/c.txt", bang = false })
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
      local q = setup()
      eq(3, q.section_below({ DEV, "select 1", TEST, "select 2", "select 3" }))
      token.tokenize = tokenize
      eq(table.concat({ DEV, "select 1", TEST }, "\n"), seen)
    end
  )

  it(
    "NUL в строке (в буфере он приходит как \\n) не сдвигает номера",
    function()
      local q = setup()
      eq(5, q.section_below({ DEV, "/*", "a\nb\nc", "*/", TEST }))
    end
  )
end)

describe(":SqlConn в обычном файле", function()
  it("записывает цель первой строкой, повторно — заменяет", function()
    local q = setup()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "\239\187\191select 1" })
    vim.b.sqltarget = { conn = "dgsql_dev", host = "dgsql", dbs = { "ics_ua97" } }
    vim.b.db = "sqlserver://old/datagroup"
    vim.b.sqlcomplete_tried = "run 1"
    answer({ "crocus_dev", "ServiceControle" })
    q.switch()
    eq({ "-- sqlquery: crocus_dev/ServiceControle", "select 1" }, t.lines(0), "BOM снят")
    eq(nil, vim.b.sqltarget, "статус забыл прежнюю цель")
    eq(nil, vim.b.db, "и дополнение — прежнюю базу")
    eq(nil, vim.b.sqlcomplete_tried)
    answer({ "dgsql_dev", "datagroup" })
    q.switch()
    eq({ "-- sqlquery: dgsql_dev/datagroup", "select 1" }, t.lines(0))
    eq(nil, vim.b.sqlquery, "буфером запроса не стал")
    vim.cmd("silent edit!")
  end)
  it("не в .sql и не в буфере запроса ничего не меняет", function()
    local q, log = setup()
    vim.cmd("enew")
    answer({})
    q.switch()
    eq(nil, vim.b.sqlctx)
    eq({ "" }, t.lines(0))
    eq(vim.log.levels.WARN, log.notes[#log.notes].level)
  end)
end)

describe(":SqlSave", function()
  it(
    "сохраняет буфер ответа в файл рядом с источником, относительный ввод — от его папки",
    function()
      local q = setup()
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
      q.save_answer()
      vim.ui.input = input
      eq(q.export_path(FILE), asked)
      eq({ "a", "2" }, read(vim.fs.dirname(FILE) .. "/answer.txt"))
      os.remove(vim.fs.dirname(FILE) .. "/answer.txt")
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
    local q = setup()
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

  local function export(q, lines, opts)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local out = out_path()
    q.export(vim.tbl_extend("force", { range = 0, args = out, bang = false }, opts or {}))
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
      local q = setup()
      local runs = stub()
      local out = export(q, BUF)
      eq({ "dgsql_dev/datagroup", "dgsql_test/datagroup" }, dests(runs))
      eq({ "SET NOCOUNT ON;", "select 1" }, runs[1].lines)
      eq({ "SET NOCOUNT ON;", "select 2" }, runs[2].lines)
      eq({ q.export_opts, q.export_opts }, { runs[1].opts, runs[2].opts })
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
    local q = setup()
    local runs = stub()
    export(q, { "\239\187\191select 0", "-- sqlquery: dgsql_test/datagroup", "select 2" })
    eq({ "dgsql_dev/ics_ua97", "dgsql_test/datagroup" }, dests(runs))
    eq({ "SET NOCOUNT ON;", "select 0" }, runs[1].lines)
    vim.cmd("silent! %bwipeout!")
  end)

  it("одна секция из выделенных строк — только её ответ", function()
    local q = setup()
    local runs = stub()
    local out = export(q, BUF, { range = 2, line1 = 4, line2 = 4 })
    eq({ "dgsql_test/datagroup" }, dests(runs))
    eq({ "n", "1" }, read(out))
    vim.cmd("silent! %bwipeout!")
  end)

  it("неизвестное подключение — не выполняется ничего", function()
    local q, log = setup()
    local runs = stub()
    local out = export(q, { "select 0", "-- sqlquery: dgsql_dev/datagroup", "select 1", "-- sqlquery: nope/x", "y" })
    eq({}, runs)
    eq(0, vim.fn.filereadable(out))
    t.truthy(log.notes[#log.notes].msg:find("nope", 1, true), "сообщение")
    vim.cmd("silent! edit!")
  end)

  it(
    "ошибка секции — дальше не идём, файл не пишется, пришедшее в окне",
    function()
      local q = setup()
      local runs, shown = stub(2)
      local lines = vim.list_extend(vim.list_slice(BUF), { "-- sqlquery: crocus_dev/Crocus", "select 3" })
      local out = export(q, lines)
      eq(2, #runs)
      eq(0, vim.fn.filereadable(out))
      eq(1, #shown)
      eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", shown[1].text)
      vim.cmd("silent! edit!")
    end
  )

  it("отмена — ничего не записано", function()
    local q = setup()
    local runs = stub(nil, 2)
    local out = export(q, BUF)
    eq(2, #runs)
    eq(0, vim.fn.filereadable(out))
    vim.cmd("silent! edit!")
  end)

  it("с ! заголовки не в счёт", function()
    local q = setup()
    local runs = stub()
    answer({ "crocus_dev", "Crocus" })
    local out = export(q, BUF, { bang = true })
    eq({ "crocus_dev/Crocus" }, dests(runs))
    eq(vim.list_extend({ "SET NOCOUNT ON;" }, BUF), runs[1].lines)
    eq({ "n", "1" }, read(out))
    vim.cmd("silent! %bwipeout!")
  end)

  describe("пачкой", function()
    local function batch(q, files, opts)
      local input = vim.ui.input
      vim.ui.input = function(o, cb)
        cb(o.default)
      end
      q.export_files(files, opts)
      vim.ui.input = input
    end
    local function source(name, lines)
      local path = F.ROOT .. "/ics_ua97/" .. name .. ".sql"
      vim.fn.writefile(lines, path)
      return path, F.ROOT .. "/ics_ua97/" .. name .. ".txt"
    end

    it("секции каждого файла — на своих подключениях", function()
      local q = setup()
      local runs = stub()
      local path, out = source("sec", BUF)
      local bare, bare_out = source("bare", { "select 0", "-- sqlquery: dgsql_test/datagroup", "select 2" })
      batch(q, { path, bare })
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
        local q, log = setup()
        local runs = stub()
        local bad, bad_out = source("bad", { "select 0", "-- sqlquery: nope/x", "y" })
        local ok, ok_out = source("ok", { "select 1" })
        batch(q, { bad, ok })
        eq({ "dgsql_dev/ics_ua97" }, dests(runs))
        eq(0, vim.fn.filereadable(bad_out))
        eq("не выгрузилось 1 из 2: bad.sql", log.notes[#log.notes].msg)
        os.remove(ok_out)
      end
    )
    it("с pick заголовки не в счёт", function()
      local q = setup()
      local runs = stub()
      local path, out = source("picked", BUF)
      answer({ "crocus_dev", "Crocus" })
      batch(q, { path }, { pick = true })
      eq({ "crocus_dev/Crocus" }, dests(runs))
      os.remove(out)
    end)
  end)
end)

describe("сервер не ответил при выборе базы", function()
  it(":SqlConn показывает ошибку, а не список", function()
    local q, log = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    local sql = require("mssql.conn")
    sql.query = function()
      return {}, "timeout"
    end
    -- список баз уже спрашивали при открытии запроса
    require("mssql.target").setup()
    vim.cmd("SqlCacheClear")
    local asked = {}
    vim.ui.select = function(items, opts, cb)
      asked[#asked + 1] = opts.prompt
      if #asked == 1 then
        cb(items[1])
      end
    end
    q.switch()
    eq(1, #asked, "спросили только подключение")
    local note = log.notes[#log.notes]
    eq(vim.log.levels.ERROR, note.level)
    t.truthy(note.msg:find("не ответил: timeout", 1, true), note.msg)
  end)
end)

describe("недопустимое имя запроса", function()
  it("обратный слеш не уводит файл из папки запросов", function()
    local q, log = setup()
    q.open_file({ args = "..\\x", bang = false })
    vim.cmd("stopinsert")
    eq(0, vim.fn.filereadable(vim.fs.dirname(q.dir) .. "/x.sql"))
    t.truthy(log.notes[#log.notes].msg:find("недопустимое имя", 1, true), log.notes[#log.notes].msg)
  end)
end)

describe(":SqlConn на базу в другом регистре", function()
  it("тот же файл: сохраняется под прежним именем, без E13", function()
    local q = setup()
    vim.fn.mkdir(q.dir, "p")
    local path = q.dir .. "/dgsql_dev@ICS_UA97.sql"
    vim.fn.writefile({ "-- sqlquery: dgsql_dev/ICS_UA97", "select 1" }, path)
    q.open_file({ args = "dgsql_dev@ICS_UA97", bang = false })
    answer({ "dgsql_dev", "ics_ua97" })
    q.switch()
    eq(path, vim.fs.normalize(vim.api.nvim_buf_get_name(0)))
    eq({ "-- sqlquery: dgsql_dev/ics_ua97", "select 1" }, read(path))
    eq(false, vim.bo.modified)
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
    local q, log = setup()
    local shown = stub()
    q.export({ range = 0, args = blocked(), bang = false })
    t.truthy(errors(log)[1].msg:find("^d%.txt не записан: E%d+:"), errors(log)[1].msg)
    eq("n\n1\n", shown[1] and shown[1].text)
  end)
  it("пачка идёт дальше, файл — в «не выгрузилось»", function()
    local q, log = setup()
    stub()
    local out = vim.fs.normalize(vim.fn.tempname()) .. "/ok.txt"
    local answers = { blocked(), out }
    local input = vim.ui.input
    vim.ui.input = function(_, cb)
      cb(table.remove(answers, 1))
    end
    local ok, err = pcall(q.export_files, { FILE, F.ROOT .. "/Crocus/d_PRC.sql" })
    vim.ui.input = input
    assert(ok, err)
    eq({ "n", "1" }, read(out))
    eq("не выгрузилось 1 из 2: a_PRC.sql", log.notes[#log.notes].msg)
  end)
  it(":SqlSave — только уведомление", function()
    local q, log = setup()
    local path = blocked()
    local input = vim.ui.input
    vim.ui.input = function(_, cb)
      cb(path)
    end
    local ok, err = pcall(q.save_answer)
    vim.ui.input = input
    assert(ok, err)
    t.truthy(errors(log)[1].msg:find("d.txt не записан", 1, true), errors(log)[1].msg)
  end)
end)

describe("путь выгрузки", function()
  it("у буфера .txt предлагается не он сам", function()
    local q = setup()
    eq("C:/r/notes.export.txt", q.export_path("C:/r/notes.txt"))
    eq("C:/r/notes.export.txt", q.export_path("C:/r/notes.TXT"))
  end)
  it("~/ и ~\\ — полный путь, ~x — обычное имя", function()
    local q = setup()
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
        q.save_answer()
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

describe("нет ни одного подключения", function()
  it("сообщение называет оба источника", function()
    local NONE = "нет подключений: ни в lua/config/sqldbs.lua, ни DB_UI_* в .env проекта"
    local q, log = setup()
    require("mssql.conn").connections = function()
      return {}
    end
    local target = require("mssql.target")
    local function last()
      return log.notes[#log.notes] and log.notes[#log.notes].msg
    end
    q.switch()
    eq(NONE, last(), ":SqlConn в файле")
    log.notes = {}
    vim.b.sqlquery = "file"
    q.switch()
    eq(NONE, last(), ":SqlConn в запросе")
    vim.b.sqlquery = nil
    eq(NONE, select(2, target.resolve(FILE)))
    log.notes = {}
    target.pick({ file = FILE, title = "x" }, function() end)
    eq(NONE, last(), "pick")
  end)
end)

describe("b:db запроса", function()
  local function marked()
    local q = setup()
    q.open_file({ args = "", bang = false })
    vim.cmd("stopinsert")
    vim.b.db = "sqlserver://old/datagroup"
    vim.b.sqlcomplete_tried = "run 1"
    return q
  end

  it("сохранение с той же строкой подключения не сбрасывает", function()
    marked()
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select 1" })
    vim.cmd("silent write")
    eq("sqlserver://old/datagroup", vim.b.db)
    eq("run 1", vim.b.sqlcomplete_tried)
  end)
  it("правка строки подключения сбрасывает", function()
    marked()
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "-- sqlquery: dgsql_dev/datagroup" })
    vim.cmd("silent write")
    eq(nil, vim.b.db)
    eq(nil, vim.b.sqlcomplete_tried)
  end)
  it(":SqlConn не оставляет прежнюю базу", function()
    local q = marked()
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    eq(nil, vim.b.db)
    eq(nil, vim.b.sqlcomplete_tried)
  end)
end)

describe("несколько курсоров", function()
  local TEXT =
    "несколько курсоров — команда не выполнена, <Esc> оставит один"
  local CASES = {
    { "mssql.object", "define", { fargs = { "dbo.x" } } },
    { "mssql.object", "rows", { fargs = { "dbo.x" } } },
    { "mssql.object", "enum", { fargs = { "1" } } },
    { "mssql.object", "usages", { args = "x", fargs = { "x" } } },
    { "mssql.object", "file", { fargs = { "dbo.x" } } },
    { "mssql.deploy", "deploy", { fargs = {} } },
    { "mssql.deploy", "deploy_commit", { fargs = {} } },
    { "mssql.query", "run", { range = 0, args = "", bang = false } },
    { "mssql.query", "export", { range = 0, args = "C:/no/such.txt", bang = false } },
    { "mssql.query", "open_file", { args = "", bang = false } },
    { "mssql.query", "switch", {} },
  }
  for _, case in ipairs(CASES) do
    local module, name, opts = unpack(case)
    it(name .. " не выполняется и говорит почему", function()
      local q, log = setup()
      local sql = require("mssql.conn")
      local ran = 0
      sql.ensure = function()
        return true
      end
      sql.sqlcmd = function()
        ran = ran + 1
        return {}
      end
      package.loaded["multicursor-nvim"] = {
        hasCursors = function()
          return true
        end,
      }
      local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      local ok, err = pcall(require(module)[name], opts)
      package.loaded["multicursor-nvim"] = nil
      assert(ok, err)
      eq(0, ran)
      eq({}, log.queries)
      eq(before, vim.api.nvim_buf_get_lines(0, 0, -1, false))
      eq({}, q.names())
      eq({ { msg = TEXT, level = vim.log.levels.WARN } }, log.notes)
    end)
  end
  it("повторы заменяют одно уведомление", function()
    package.loaded["multicursor-nvim"] = {
      hasCursors = function()
        return true
      end,
    }
    local sql = t.fresh()
    local notify, ids = vim.notify, {}
    vim.notify = function(_, _, opts)
      ids[#ids + 1] = opts.id
    end
    local ok, err = pcall(function()
      sql.many_cursors("a")
      sql.many_cursors("b")
    end)
    vim.notify = notify
    package.loaded["multicursor-nvim"] = nil
    assert(ok, err)
    eq(2, #ids)
    t.truthy(ids[1] and ids[1] == ids[2], "постоянный id")
  end)
end)

describe("открытие файла выгрузки", function()
  ---Выгрузка, ответ на которую придёт по reply().
  local function start()
    local q = setup()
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
      q.export({ range = 0, args = out, bang = false })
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
    local q, log = setup()
    local sql = require("mssql.conn")
    local r = { q = q, log = log, runs = {}, shown = {}, events = {}, titles = {} }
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
    r.q.run({ range = 0, bang = false })
    eq(2, #r.runs)
    eq({ "sqlcmd вернул 1 (dgsql_dev/datagroup)" }, errors(r))
    eq("-- sqlquery: dgsql_dev/datagroup\nn\n1\n\n-- sqlquery: dgsql_test/datagroup\nn\n2\n", r.shown[1].text)
    eq("запрос @ 2 секций", r.shown[1].title)
    eq(FILE, r.shown[1].ctx.file)
    eq({ "origin", "run", "run" }, r.events)
    eq({ width = 8000, trunc = r.q.column_width }, r.runs[1].opts)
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
    r.q.run({ range = 0, bang = false })
    eq("запрос @ dgsql_dev/ics_ua97", r.shown[1].title)
    eq("n\n1\n\n", r.shown[1].text)
    eq({ file = FILE, conn = "dgsql_dev", db = "ics_ua97" }, r.shown[1].ctx)
    eq({ "sqlcmd вернул 1 (dgsql_dev/ics_ua97)" }, errors(r))
    eq({ "origin", "run" }, r.events)
    eq({ width = 8000, trunc = r.q.column_width }, r.runs[1].opts)
    eq("выполняется на dgsql_dev/ics_ua97… (<leader>dc — отменить)", r.runs[1].progress)
    eq("SqlQuery", r.runs[1].title)
    vim.cmd("silent edit!")
  end)

  it(
    ":SqlRun: от выделения осталась одна секция — всё равно секции",
    function()
      local r = stub()
      fill(BUF)
      r.q.run({ range = 2, line1 = 4, line2 = 4, bang = false })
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
      r.q.run({ range = 0, bang = true })
      r.q.export({ range = 0, args = out, bang = true })
      r.q.export_files({ FILE, F.ROOT .. "/Crocus/d_PRC.sql" }, { pick = true })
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
      r.q.export({ range = 0, args = "", bang = true })
    end)
    eq({ "input", "select Запрос к:", "select База на crocus_dev:", "origin", "run" }, r.events)
    eq("выгрузка @ crocus_dev/Crocus", r.shown[1].title)
    eq("n\n1\n\n", r.shown[1].text)
    eq(FILE, r.shown[1].ctx.file)
    eq("SqlExport", r.runs[1].title)
    eq(r.q.export_opts, r.runs[1].opts)
    eq("выгрузка с crocus_dev/Crocus… (<leader>dc — отменить)", r.runs[1].progress)
    vim.cmd("silent edit!")
  end)

  it(":SqlExport: origin — один, до первого запуска", function()
    local r = stub()
    fill(BUF)
    r.q.export({ range = 0, args = out_path(), bang = false })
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
        r.q.export_files({ FILE, path }, { pick = true })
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
      r.q.export_files({ FILE }, { pick = true })
    end)
    eq("отменено", r.log.notes[#r.log.notes].msg)
    eq("SqlExport", r.titles[#r.titles])
  end)
end)
