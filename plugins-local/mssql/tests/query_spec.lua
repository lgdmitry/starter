-- Запросы (mssql.query): файл запроса, привязка к подключению, наследование его новым
-- запросом и смена через :SqlConn.

local t = require("helpers")
local F = require("fixtures")
local describe, it, eq = t.describe, t.it, t.eq

local FILE = F.FILE
local answer, read, setup = F.answer, F.read, F.setup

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
  it(
    "файл из одной строки подключения открывается без ошибки",
    function()
      local q = setup()
      vim.fn.mkdir(q.dir, "p")
      vim.fn.writefile({ "-- sqlquery: dgsql_test/datagroup" }, q.dir .. "/bare.sql")
      q.open_file({ args = "bare", bang = false })
      eq({ 1, 0 }, vim.api.nvim_win_get_cursor(0))
      eq(false, vim.bo.modified)
      eq({ conn = "dgsql_test", db = "datagroup", file = "" }, vim.b.sqlctx)
    end
  )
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
    { "mssql.sections", "run", { range = 0, args = "", bang = false } },
    { "mssql.export", "export", { range = 0, args = "C:/no/such.txt", bang = false } },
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

describe("папка запросов в репозитории", function()
  local AUTO = "dgsql_dev@ics_ua97"

  ---Репозиторий со scratchpad; скобки в имени — чтобы путь не поняли как шаблон.
  local function scratch_repo(name)
    local root = t.repo({
      name = name or "scratch[1]",
      files = {
        ["ics_ua97/a_PRC.sql"] = "select 1",
        [".claude/scratchpad/dgsql_dev@datagroup.sql"] = "-- не запрос: лежит рядом с папкой",
      },
    })
    return root, root .. "/.claude/scratchpad/sqlquery"
  end

  local function open(path)
    vim.cmd("silent edit " .. vim.fn.fnameescape(path))
  end

  local function current()
    return vim.fs.normalize(vim.api.nvim_buf_get_name(0))
  end

  local function new_query(q, args)
    answer({ "dgsql_dev", "ics_ua97" })
    q.open_file({ args = args or "", bang = true })
  end

  local function put(dir, name, old)
    vim.fn.mkdir(dir, "p")
    local path = dir .. "/" .. name .. ".sql"
    vim.fn.writefile({ "-- sqlquery: dgsql_dev/datagroup", "" }, path)
    if old then
      local time = os.time() - 86400 * 2
      vim.uv.fs_utime(path, time, time)
    end
    return path
  end

  it("файл в репозитории — запрос там же и привязан", function()
    local q = setup()
    local root, dir = scratch_repo()
    open(root .. "/ics_ua97/a_PRC.sql")
    new_query(q)
    eq(dir .. "/" .. AUTO .. ".sql", current())
    eq("file", vim.b.sqlquery)
    eq({ conn = "dgsql_dev", db = "ics_ua97", file = "" }, vim.b.sqlctx)
    -- из самого запроса — в ту же папку
    q.open_file({ args = "", bang = false })
    eq(dir .. "/" .. AUTO .. "~2.sql", current())
    eq(0, vim.fn.isdirectory(q.dir), "общая не заводится")
  end)

  it("без scratchpad и вне репозитория — в общую папку", function()
    local q = setup()
    local root = scratch_repo()
    vim.cmd.cd(vim.fn.fnameescape(root))
    open(FILE)
    new_query(q)
    eq(q.dir .. "/" .. AUTO .. ".sql", current())
    eq(0, vim.fn.isdirectory(F.ROOT .. "/.claude/scratchpad"), "scratchpad сами не создаём")
    open(vim.fs.normalize(vim.fn.tempname()) .. ".sql")
    new_query(q)
    eq(q.dir .. "/" .. AUTO .. "~2.sql", current())
  end)

  it("буфер без файла — по рабочей папке", function()
    local q = setup()
    local root, dir = scratch_repo()
    vim.cmd.cd(vim.fn.fnameescape(root))
    vim.cmd("enew")
    new_query(q)
    eq(dir .. "/" .. AUTO .. ".sql", current())
  end)

  it(":SqlConn и q переименовывают, не меняя папки", function()
    local q = setup()
    local root, dir = scratch_repo()
    open(root .. "/ics_ua97/a_PRC.sql")
    new_query(q)
    vim.api.nvim_buf_set_lines(0, 1, -1, false, { "select * from Orders" })
    answer({ "crocus_dev", "Crocus" })
    q.switch()
    eq(dir .. "/crocus_dev@Crocus.sql", current())
    vim.fn.maparg("q", "n", false, true).callback()
    eq(1, vim.fn.filereadable(dir .. "/crocus_dev@Crocus~Orders.sql"))
    eq(0, vim.fn.isdirectory(q.dir))
  end)

  it("имена — из своей папки и общей, открывается своя", function()
    local q = setup()
    local root, dir = scratch_repo()
    put(q.dir, "common")
    put(q.dir, "both")
    put(dir, "both")
    put(dir, "own")
    eq({ "both", "common" }, q.names(), "из другого репозитория — только общие")
    open(root .. "/ics_ua97/a_PRC.sql")
    eq({ "both", "common", "own" }, q.names())
    q.open_file({ args = "both", bang = false })
    eq(dir .. "/both.sql", current())
    q.open_file({ args = "common", bang = false })
    eq(q.dir .. "/common.sql", current())
  end)

  it(
    "prune чистит папку репозитория, не трогая ни соседей, ни чужой репозиторий",
    function()
      local q = setup()
      local root, dir = scratch_repo()
      local _, other = scratch_repo("other")
      local beside = put(root .. "/.claude/scratchpad", "dgsql_dev@datagroup", true)
      local foreign = put(other, "dgsql_dev@datagroup", true)
      local stale = put(dir, "dgsql_dev@datagroup", true)
      local mine = put(dir, "my", true)
      local common = put(q.dir, "dgsql_dev@datagroup~2", true)
      vim.cmd.cd(vim.fn.fnameescape(root))
      vim.cmd("enew")
      q.prune()
      local function left(path)
        return vim.fn.filereadable(path) == 1
      end
      eq({ beside = true, foreign = true, stale = false, mine = true, common = false }, {
        beside = left(beside),
        foreign = left(foreign),
        stale = left(stale),
        mine = left(mine),
        common = left(common),
      })
    end
  )

  it(
    "запрос другого репозитория (из сессии) тоже привязывается",
    function()
      setup()
      local _, dir = scratch_repo()
      open(put(dir, "own"))
      eq("file", vim.b.sqlquery)
      eq("datagroup", vim.b.sqlctx.db)
    end
  )
end)
