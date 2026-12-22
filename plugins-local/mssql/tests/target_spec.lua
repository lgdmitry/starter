-- Куда идёт файл: подключение и базы по правилам репозитория (mssql.target).

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

local fx = require("fixtures")
local SERVERS, CONNS, ROOT, PLAIN = fx.SERVERS, fx.CONNS, fx.ROOT, fx.PLAIN

local function setup()
  local sql = t.fresh()
  local log = t.stub_sql(sql, SERVERS, CONNS)
  return require("mssql.target"), sql, log
end

local conn = fx.conn

describe("resolve_connection", function()
  it("по умолчанию — сервер окружения default", function()
    local target = setup()
    eq("dgsql_dev", target.resolve_connection(ROOT .. "/ics_ua97/a_PRC.sql", CONNS).name)
  end)
  it("environment верхней папки из topFolderMasks", function()
    local target = setup()
    eq("crocus_dev", target.resolve_connection(ROOT .. "/Crocus/d_PRC.sql", CONNS).name)
  end)
  it("environment своего правила PATH_RULES", function()
    local target = setup()
    eq("crocus_dev", target.resolve_connection(ROOT .. "/ServiceControle/e_PRC.sql", CONNS).name)
    eq("crocus_dev", target.resolve_connection(ROOT .. "/DataGroupWebService/Crocus/w_PRC.sql", CONNS).name)
  end)
  it("Alter/**: environment по первой строке", function()
    local target = setup()
    eq("crocus_dev", target.resolve_connection(ROOT .. "/Alter/Alter_2609/crocus.sql", CONNS).name)
    eq("dgsql_dev", target.resolve_connection(ROOT .. "/Alter/Alter_2609/buh.sql", CONNS).name)
  end)
  it("без repo-conventions: dev-сервер, где есть база первой папки", function()
    local target = setup()
    eq("dgsql_dev", target.resolve_connection(PLAIN .. "/DEV_NEW/x_PRC.sql", CONNS).name)
  end)
end)

describe("resolve_databases", function()
  it("по пути", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/ics_ua97/a_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({ "ics_ua97" }, dbs)
    eq("по пути ics_ua97/**", how)
  end)
  it("более длинный префикс раньше короткого", function()
    local target = setup()
    eq({ "datagroup" }, (target.resolve_databases(ROOT .. "/ics_ua97/bk/b_PRC.sql", conn("dgsql_dev"), CONNS)))
  end)
  it("ics_ua97/idf/**, ics_ua97/BillingInBuh/** и ics_ua97/SAP/** — datagroup", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/ics_ua97/idf/i_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup" }, dbs)
    eq("по пути ics_ua97/idf/**", how)
    eq(
      { "datagroup" },
      (target.resolve_databases(ROOT .. "/ics_ua97/BillingInBuh/h_PRC.sql", conn("dgsql_dev"), CONNS))
    )
    eq({ "datagroup" }, (target.resolve_databases(ROOT .. "/ics_ua97/SAP/sap_PRC.sql", conn("dgsql_dev"), CONNS)))
  end)
  it("bk/saft/** — datagroup по правилу bk/", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/bk/saft/s_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup" }, dbs)
    eq("по пути bk/**", how)
  end)
  it(
    "правило подошло, а базы на сервере нет — пусто, без базы из URL",
    function()
      local target = setup()
      local dbs, how = target.resolve_databases(ROOT .. "/Crocus/d_PRC.sql", conn("dgsql_dev"), CONNS)
      eq({}, dbs)
      t.truthy(how:find("нужна база Crocus", 1, true), "причина в how")
    end
  )
  it("сторож даёт несколько баз", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/ics_ua97/g_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup", "ics_ua97" }, dbs)
    eq("usBases 0x3000000", how)
  end)
  it("реестр usBases читается с сервера, куда едет файл", function()
    local target, _, log = setup()
    local dbs = target.resolve_databases(ROOT .. "/Crocus/copied_PRC.sql", conn("crocus_dev"), CONNS)
    -- чужой сторож, скопированный из ics_ua97: на crocus его баз нет — решает путь
    eq({ "Crocus" }, dbs)
    local registry = vim.tbl_filter(function(q)
      return q:find("usBases", 1, true) ~= nil
    end, log.queries)
    eq(1, #registry)
    t.truthy(registry[1]:find("^crocus/icsMaster"), "реестр с crocus: " .. registry[1])
  end)
  it("сторож с битом Crocus на crocus — Crocus, хотя путь ведёт в datagroup", function()
    local target = setup()
    local file = ROOT .. "/ics_ua97/bk/both_PRC.sql"
    local dbs, how = target.resolve_databases(file, conn("crocus_dev"), CONNS)
    eq({ "Crocus" }, dbs)
    eq("usBases 0xb000000", how)
    eq({ "datagroup", "ics_ua97" }, (target.resolve_databases(file, conn("dgsql_dev"), CONNS)))
  end)
  it("DataGroupWebService/Crocus/** — Crocus", function()
    local target = setup()
    local file = ROOT .. "/DataGroupWebService/Crocus/w_PRC.sql"
    eq({ "Crocus" }, (target.resolve_databases(file, conn("crocus_dev"), CONNS)))
  end)
  it("условный блок без DROP сторожем не считается", function()
    local target = setup()
    eq({ "ics_ua97" }, (target.resolve_databases(ROOT .. "/ics_ua97/c_TAB.sql", conn("dgsql_dev"), CONNS)))
  end)
  it("Alter/**: база по первой строке, BOM не мешает", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/Alter/Alter_2609/buh.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup" }, dbs)
    eq("по первой строке «-- buh»", how)
  end)
  it("Alter/**: несколько баз через запятую", function()
    local target = setup()
    eq(
      { "ics_ua97", "icsMaster" },
      (target.resolve_databases(ROOT .. "/Alter/Alter_2609/ua_master.sql", conn("dgsql_dev"), CONNS))
    )
  end)
  it("Alter/**: dev и DUP_Old_Data", function()
    local target = setup()
    eq(
      { "DEV_NEW", "DUP_Old_Data" },
      (target.resolve_databases(ROOT .. "/Alter/Alter_2609/dev_dup.sql", conn("dgsql_dev"), CONNS))
    )
  end)
  it("Alter/**: crocus", function()
    local target = setup()
    eq({ "Crocus" }, (target.resolve_databases(ROOT .. "/Alter/Alter_2609/crocus.sql", conn("crocus_dev"), CONNS)))
  end)
  it("Alter/**: незнакомое имя — отказ целиком", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/Alter/Alter_2609/unknown.sql", conn("dgsql_dev"), CONNS)
    eq({}, dbs)
    t.truthy(how:find("«bhh» — не база", 1, true), how)
  end)
  it(
    "Alter/**: закомментированный код или нет комментария — отказ, не база из URL",
    function()
      local target = setup()
      eq({}, (target.resolve_databases(ROOT .. "/Alter/Alter_2609/code.sql", conn("dgsql_dev"), CONNS)))
      eq({}, (target.resolve_databases(ROOT .. "/Alter/Alter_2609/none.sql", conn("dgsql_dev"), CONNS)))
    end
  )
  it("Alter/**: базы нет на сервере — с причиной", function()
    local target = setup()
    local dbs, how = target.resolve_databases(ROOT .. "/Alter/Alter_2609/crocus.sql", conn("dgsql_dev"), CONNS)
    eq({}, dbs)
    t.truthy(how:find("нужна база Crocus", 1, true), how)
  end)
  it("без правил: база из первой папки", function()
    local target = setup()
    local dbs, how = target.resolve_databases(PLAIN .. "/DEV_NEW/x_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({ "DEV_NEW" }, dbs)
    eq("база из пути", how)
  end)
  it("без правил и без такой базы: база из URL", function()
    local target = setup()
    local dbs, how = target.resolve_databases(PLAIN .. "/misc/y.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup" }, dbs)
    eq("база из URL", how)
  end)
end)

describe("resolve", function()
  it("подключение и базы по правилам", function()
    local target = setup()
    local r = target.resolve(ROOT .. "/ics_ua97/a_PRC.sql")
    eq("dgsql_dev", r.conn.name)
    eq({ "ics_ua97" }, r.dbs)
    eq("по пути ics_ua97/**", r.how)
    eq(#CONNS, #r.list)
  end)
  it("подключение выбрано руками — по правилам только базы", function()
    local target = setup()
    local r = target.resolve(ROOT .. "/icsMaster/f_PRC.sql", CONNS, conn("crocus_dev"))
    eq("crocus_dev", r.conn.name)
    eq({ "icsMaster" }, r.dbs)
  end)
  it("нет подключений", function()
    local target = setup()
    eq(
      { nil, "нет подключений: ни в lua/config/sqldbs.lua, ни DB_UI_* в .env проекта" },
      { target.resolve(ROOT .. "/ics_ua97/a_PRC.sql", {}) }
    )
  end)
  it("подключение не определилось", function()
    local target = setup()
    eq({ nil, "не определилось подключение" }, { target.resolve(PLAIN .. "/misc/y.sql") })
  end)
  it("база не определилась — с причиной", function()
    local target = setup()
    local r, why = target.resolve(ROOT .. "/Crocus/d_PRC.sql", CONNS, conn("dgsql_dev"))
    eq(nil, r)
    t.truthy(why:find("^не определилась база %(для crocus/%*%*"), why)
  end)
end)

describe("цель первой строкой", function()
  it(
    "подключение и база из строки, регистр базы — как на сервере",
    function()
      local target = setup()
      local r = target.resolve(PLAIN .. "/misc/pinned.sql")
      eq("crocus_dev", r.conn.name)
      eq({ "ServiceControle" }, r.dbs)
      t.truthy(r.how:find("sqlquery", 1, true), r.how)
    end
  )
  it("важнее правил репозитория", function()
    local target = setup()
    local r = target.resolve(ROOT .. "/icsMaster/pinned.sql")
    eq("dgsql_dev", r.conn.name)
    eq({ "icsMaster" }, r.dbs)
  end)
  it("незнакомое подключение — не правила, а вопрос", function()
    local target = setup()
    eq(nil, target.resolve_connection(PLAIN .. "/misc/typo.sql", CONNS))
  end)
  it("базы нет на сервере — отказ с причиной", function()
    local target = setup()
    local dbs, how = target.resolve_databases(PLAIN .. "/misc/nodb.sql", conn("crocus_dev"), CONNS)
    eq({}, dbs)
    t.truthy(how:find("базы ics_ua97 на crocus_dev нет", 1, true), how)
  end)
  it("подключение выбрано руками другое — база по правилам", function()
    local target = setup()
    local dbs, how = target.resolve_databases(PLAIN .. "/misc/pinned.sql", conn("dgsql_dev"), CONNS)
    eq({ "datagroup" }, dbs)
    eq("база из URL", how)
  end)
  it("строка из несохранённого буфера", function()
    local target = setup()
    local path = PLAIN .. "/misc/y.sql"
    vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- sqlquery: dgsql_dev/ics_ua97" })
    eq({ conn = "dgsql_dev", db = "ics_ua97" }, target.pinned(path))
    vim.cmd("silent bwipeout!")
  end)
  -- два буфера на один путь nvim на Windows создать не даёт — подставляем список
  it("незагруженный буфер того же пути поиск не обрывает", function()
    local target = setup()
    local path = PLAIN .. "/misc/y.sql"
    local api = vim.api
    local saved = {}
    local function fake(name, fn)
      saved[name], api[name] = api[name], fn
    end
    fake("nvim_list_bufs", function()
      return { 901, 902 }
    end)
    fake("nvim_buf_get_name", function()
      return path
    end)
    fake("nvim_buf_is_loaded", function(buf)
      return buf == 902
    end)
    fake("nvim_buf_get_lines", function(buf)
      assert(buf == 902, "читают незагруженный буфер")
      return { "-- sqlquery: dgsql_dev/ics_ua97" }
    end)
    local ok, got = pcall(target.pinned, path)
    for name, fn in pairs(saved) do
      api[name] = fn
    end
    t.truthy(ok, tostring(got))
    eq({ conn = "dgsql_dev", db = "ics_ua97" }, got)
  end)
  it("на другие серверы не уезжает", function()
    local target = setup()
    eq({}, target.other_servers(ROOT .. "/icsMaster/pinned.sql", conn("dgsql_dev"), { "icsMaster" }, CONNS))
  end)
end)

describe("other_servers", function()
  it("icsMaster уезжает и на второй сервер", function()
    local target = setup()
    local out = target.other_servers(ROOT .. "/icsMaster/f_PRC.sql", conn("dgsql_dev"), { "icsMaster" }, CONNS)
    eq(1, #out)
    eq("crocus_dev", out[1].conn.name)
    eq({ "icsMaster" }, out[1].databases)
  end)
  it("Alter/** с -- master — только на свой сервер", function()
    local target = setup()
    local r = target.resolve(ROOT .. "/Alter/Alter_2609/ua_master.sql")
    eq({}, target.other_servers(ROOT .. "/Alter/Alter_2609/ua_master.sql", r.conn, r.dbs, CONNS))
  end)
  it("обычные базы — только на свой сервер", function()
    local target = setup()
    eq({}, target.other_servers(ROOT .. "/ics_ua97/a_PRC.sql", conn("dgsql_dev"), { "ics_ua97" }, CONNS))
  end)
  it("без repo-conventions — никуда", function()
    local target = setup()
    eq({}, target.other_servers(PLAIN .. "/misc/y.sql", conn("dgsql_dev"), { "icsMaster" }, CONNS))
  end)
end)

describe("pick", function()
  ---pick с подставленным выбором подключения; колбэк синхронный, когда вопросов нет.
  local function pick(opts, choose)
    local target, sql, log = setup()
    sql.select = function(list, _, cb)
      cb(choose and sql.by_name(list, choose) or nil)
    end
    local got
    target.pick(opts, function(c, dbs, file, how)
      got = { conn = c.name, dbs = dbs, file = file, how = how }
    end)
    return got, log
  end

  it("по правилам с url_fallback: база подключения — последней", function()
    local got = pick({ file = ROOT .. "/ServiceControle/e_PRC.sql", url_fallback = true })
    eq("crocus_dev", got.conn)
    eq({ "ServiceControle", "Crocus" }, got.dbs)
    eq("по пути servicecontrole/**, потом база из URL", got.how)
  end)
  it("руками (!) с url_fallback: база подключения — первой", function()
    local got = pick({ file = ROOT .. "/ServiceControle/e_PRC.sql", url_fallback = true, bang = true }, "crocus_dev")
    eq({ "Crocus", "ServiceControle" }, got.dbs)
    eq("база подключения, потом по пути servicecontrole/**", got.how)
  end)
  it("правила базы не дали — только база из URL", function()
    local got = pick({ file = ROOT .. "/Crocus/d_PRC.sql", url_fallback = true, name = "dgsql_dev" })
    eq({ "datagroup" }, got.dbs)
    t.truthy(got.how:find("^база из URL, для crocus/%*%*"), got.how)
  end)
  it("база из URL уже среди баз файла — не дублируется", function()
    local got = pick({ file = ROOT .. "/Crocus/d_PRC.sql", url_fallback = true })
    eq({ "Crocus" }, got.dbs)
  end)
  it("без url_fallback и без базы — отказ с причиной", function()
    local got, log = pick({ file = ROOT .. "/Crocus/d_PRC.sql", name = "dgsql_dev", hint = ". подсказка" })
    eq(nil, got)
    t.truthy(log.notes[1].msg:find("не определена база: для crocus/", 1, true), log.notes[1].msg)
    t.truthy(log.notes[1].msg:find(". подсказка$"), "hint в конце")
  end)
  it("явная база важнее правил", function()
    local got = pick({ file = ROOT .. "/ics_ua97/a_PRC.sql", database = "DEV_NEW" })
    eq({ "DEV_NEW" }, got.dbs)
    eq("база указана явно", got.how)
  end)
  it("контекст окна: его подключение и база", function()
    local got = pick({
      file = "sql://whatever",
      ctx = { file = ROOT .. "/ics_ua97/a_PRC.sql", conn = "crocus_dev", db = "ServiceControle" },
    })
    eq("crocus_dev", got.conn)
    eq({ "ServiceControle" }, got.dbs)
    eq(ROOT .. "/ics_ua97/a_PRC.sql", got.file)
  end)
  it(
    "неизвестное подключение по имени — ошибка, колбэк не зовётся",
    function()
      local got, log = pick({ file = ROOT .. "/ics_ua97/a_PRC.sql", name = "nope" })
      eq(nil, got)
      eq("нет подключения nope", log.notes[1].msg)
    end
  )
  it("отмена выбора подключения", function()
    local got, log = pick({ file = ROOT .. "/ics_ua97/a_PRC.sql", bang = true }, nil)
    eq(nil, got)
    eq("отменено", log.notes[1].msg)
  end)
end)

describe("search_order", function()
  local target = setup()
  local function order(...)
    return { target.search_order(...) }
  end
  it("по правилам — база из URL последней", function()
    eq(
      { { "ServiceControle", "Crocus" }, "p, потом база из URL", false },
      order({ "ServiceControle" }, "p", "Crocus")
    )
  end)
  it("руками — первой, остальные следом", function()
    eq(
      { { "Crocus", "ServiceControle" }, "база подключения, потом p", false },
      order({ "ServiceControle", "crocus" }, "p", "Crocus", true)
    )
  end)
  it("руками и баз по правилам нет — только она", function()
    eq({ { "Crocus" }, "база подключения", false }, order({}, nil, "Crocus", true))
  end)
  it("уже среди баз файла — порядок не трогаем", function()
    eq({ { "a", "crocus", "b" }, "p", false }, order({ "a", "crocus", "b" }, "p", "Crocus"))
  end)
  it(
    "баз по правилам нет — только она, и это запасной вариант",
    function()
      eq({ { "Crocus" }, "база из URL, нужна X", true }, order({}, "нужна X", "Crocus"))
      eq({ { "Crocus" }, "база из URL, правила базы не дали", true }, order({}, nil, "Crocus"))
    end
  )
  it("в URL базы нет — как было", function()
    eq({ { "a" }, "p", false }, order({ "a" }, "p", ""))
  end)
end)

describe("несколько BOM в начале файла", function()
  local BOM = "\239\187\191"
  it("Alter/**: базу первой строки они не прячут", function()
    local target = setup()
    local path = ROOT .. "/Alter/Alter_2609/bom.sql"
    vim.fn.writefile({ BOM:rep(2) .. "-- buh", "select 1" }, path)
    local dbs, how = target.resolve_databases(path, conn("dgsql_dev"), CONNS)
    os.remove(path)
    eq({ "datagroup" }, dbs, how)
  end)
end)

describe("сторож: запись маски и порядок условий", function()
  -- 0x3000000 десятичным числом
  local DECIMAL = "50331648"
  local function guard(where)
    return ([[
if not exists (select 1 from icsMaster.dbo.usBases
                where %s)
begin
  DROP PROC dbo.SomeProc
end
go
]]):format(where)
  end
  local root = t.repo({
    name = "guards",
    files = {
      ["ics_ua97/dec_PRC.sql"] = guard("dbName = DB_NAME() and OptionsDB & " .. DECIMAL .. " <> 0"),
      ["ics_ua97/rev_PRC.sql"] = guard("OptionsDB & 0x3000000 <> 0 and dbName = DB_NAME()"),
      ["ics_ua97/revdec_PRC.sql"] = guard("OptionsDB&" .. DECIMAL .. "<>0 and dbName=db_name()"),
      ["ics_ua97/odd_PRC.sql"] = guard("dbName = DB_NAME() and (OptionsDB & @mask) <> 0"),
      ["ics_ua97/odd_exists_PRC.sql"] = "if exists (select 1 from icsMaster.dbo.usBases\n"
        .. "  where dbName = DB_NAME() and OptionsDB & @m = 0)\n  drop view dbo.v\n",
      -- не DROP объекта: условное содержимое, предупреждать не о чем
      ["ics_ua97/cond_TAB.sql"] = "if not exists (select 1 from icsMaster.dbo.usBases\n"
        .. "  where dbName = DB_NAME() and OptionsDB & @m <> 0)\n  create index ix on dbo.t (a)\n",
    },
  })
  local function dbs_of(file)
    local target = setup()
    return target.resolve_databases(root .. "/ics_ua97/" .. file, conn("dgsql_dev"), CONNS)
  end

  for _, case in ipairs({
    { "десятичная маска", "dec_PRC.sql", "usBases " .. DECIMAL },
    { "сначала OptionsDB, потом dbName", "rev_PRC.sql", "usBases 0x3000000" },
    { "обратный порядок и десятичная", "revdec_PRC.sql", "usBases " .. DECIMAL },
  }) do
    it(case[1], function()
      local dbs, how = dbs_of(case[2])
      eq({ "datagroup", "ics_ua97" }, dbs)
      eq(case[3], how)
    end)
  end
  it("маска не разобралась — база как раньше, но с пометкой", function()
    for _, file in ipairs({ "odd_PRC.sql", "odd_exists_PRC.sql" }) do
      local dbs, how = dbs_of(file)
      eq({ "ics_ua97" }, dbs, file)
      eq("по пути ics_ua97/**, сторож не разобран", how, file)
    end
  end)
  it("условное содержимое без DROP — без пометки", function()
    local _, how = dbs_of("cond_TAB.sql")
    eq("по пути ics_ua97/**", how)
  end)
end)

describe("сервер не ответил — это не «базы нет»", function()
  ---target с серверами, у которых можно «выключить» ответ: down.dgsql = "timeout".
  local function flaky(down)
    local sql = t.fresh()
    local servers = vim.deepcopy(SERVERS)
    for host, err in pairs(down) do
      servers[host].down = err
    end
    local log = t.stub_sql(sql, servers, CONNS)
    return require("mssql.target"), servers, log, sql
  end

  local SILENT = "dgsql_dev не ответил: timeout"

  for _, case in ipairs({
    { "по правилу пути", ROOT .. "/ics_ua97/a_PRC.sql" },
    { "по первой строке Alter-файла", ROOT .. "/Alter/Alter_2609/buh.sql" },
    { "по папке (без правил)", PLAIN .. "/DEV_NEW/x_PRC.sql" },
    { "по маске сторожа", ROOT .. "/ics_ua97/g_PRC.sql" },
  }) do
    it(case[1], function()
      local target = flaky({ dgsql = "timeout" })
      local dbs, how, failed = target.resolve_databases(case[2], conn("dgsql_dev"), CONNS)
      eq({}, dbs)
      eq(SILENT, how)
      eq(true, failed)
    end)
  end
  it("по строке цели", function()
    local target = flaky({ crocus = "timeout" })
    local dbs, how = target.resolve_databases(PLAIN .. "/misc/pinned.sql", conn("crocus_dev"), CONNS)
    eq({}, dbs)
    eq("crocus_dev не ответил: timeout", how)
  end)
  it("реестр usBases не ответил — по маске не «пусто»", function()
    local target, _, _, sql = flaky({})
    local query = sql.query
    sql.query = function(c, db, text)
      if text:find("usBases", 1, true) then
        return {}, "timeout"
      end
      return query(c, db, text)
    end
    local dbs, how = target.resolve_databases(ROOT .. "/ics_ua97/g_PRC.sql", conn("dgsql_dev"), CONNS)
    eq({}, dbs)
    eq(SILENT, how)
    sql.query = query
    target.setup()
    vim.cmd("SqlCacheClear")
    eq({ "datagroup", "ics_ua97" }, (target.resolve_databases(ROOT .. "/ics_ua97/g_PRC.sql", conn("dgsql_dev"), CONNS)))
  end)
  it("ошибка не кэшируется, но несколько секунд помнится", function()
    local target, servers, log = flaky({ dgsql = "timeout" })
    local file = ROOT .. "/ics_ua97/a_PRC.sql"
    target.resolve_databases(file, conn("dgsql_dev"), CONNS)
    servers.dgsql.down = nil
    local _, how = target.resolve_databases(file, conn("dgsql_dev"), CONNS)
    eq(SILENT, how)
    eq(1, #log.queries, "повторного тайм-аута не ждём")
    target.setup()
    vim.cmd("SqlCacheClear")
    eq({ "ics_ua97" }, (target.resolve_databases(file, conn("dgsql_dev"), CONNS)))
  end)
  it("по истечении срока — новый запрос", function()
    local target, servers = flaky({ dgsql = "timeout" })
    target.failure_ttl = 0
    local file = ROOT .. "/ics_ua97/a_PRC.sql"
    target.resolve_databases(file, conn("dgsql_dev"), CONNS)
    servers.dgsql.down = nil
    eq({ "ics_ua97" }, (target.resolve_databases(file, conn("dgsql_dev"), CONNS)))
  end)
  it(
    "один из dev-серверов молчит — подключение не угадывается",
    function()
      local target = flaky({ crocus = "timeout" })
      local chosen, why = target.resolve_connection(PLAIN .. "/DEV_NEW/x_PRC.sql", CONNS)
      eq(nil, chosen)
      eq("crocus_dev не ответил: timeout", why)
      local resolved, reason = target.resolve(PLAIN .. "/DEV_NEW/x_PRC.sql", CONNS)
      eq(nil, resolved)
      eq(why, reason)
    end
  )
  it("pick: причина и вопрос, какое подключение", function()
    local target, _, log, sql = flaky({ crocus = "timeout" })
    local asked
    sql.select = function(_, _, cb)
      asked = true
      cb(nil)
    end
    target.pick({ file = PLAIN .. "/DEV_NEW/x_PRC.sql" }, function() end)
    eq(true, asked)
    eq("crocus_dev не ответил: timeout", log.notes[1].msg)
  end)
  it("pick: сервер молчит — сообщение, а не база из URL", function()
    local target, _, log = flaky({ dgsql = "timeout" })
    local called
    target.pick({ file = ROOT .. "/ics_ua97/a_PRC.sql", url_fallback = true }, function()
      called = true
    end)
    eq(nil, called)
    eq({ { msg = SILENT, level = vim.log.levels.ERROR } }, log.notes)
  end)
  it("другие серверы: неизвестно, есть ли там объект, — отказ", function()
    local target = flaky({ crocus = "timeout" })
    local also, why = target.other_servers(ROOT .. "/icsMaster/f_PRC.sql", conn("dgsql_dev"), { "icsMaster" }, CONNS)
    eq(nil, also)
    t.truthy(why:find("^crocus_dev не ответил: timeout"), why)
    t.truthy(why:find(":SqlDeploy!", 1, true), why)
  end)
  it("список баз — ошибка, а не пустой список", function()
    local target = flaky({ dgsql = "timeout" })
    local dbs, err = target.databases(conn("dgsql_dev"))
    eq(nil, dbs)
    eq(SILENT, err)
  end)
end)

describe("файл в UTF-16", function()
  for _, order in ipairs({ "le", "be" }) do
    it("цель первой строкой, " .. order, function()
      local target = setup()
      local path = PLAIN .. "/misc/utf16.sql"
      fx.write_utf16(path, { "-- sqlquery: crocus_dev/ServiceControle", "select 1" }, order)
      local r = target.resolve(path)
      os.remove(path)
      eq("crocus_dev", r and r.conn.name)
      eq({ "ServiceControle" }, r.dbs)
    end)
    it("Alter/**: база первой строкой, " .. order, function()
      local target = setup()
      local path = ROOT .. "/Alter/Alter_2609/utf16.sql"
      fx.write_utf16(path, { "-- buh", "select 1" }, order)
      local dbs, how = target.resolve_databases(path, conn("dgsql_dev"), CONNS)
      os.remove(path)
      eq({ "datagroup" }, dbs, how)
    end)
  end
end)

describe("Alter/** со строкой цели первой", function()
  local function file(name, text)
    local path = ROOT .. "/Alter/Alter_2609/" .. name
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return path
  end

  it(
    "на другом подключении база берётся из следующей строки, BOM не мешает",
    function()
      local target = setup()
      local path =
        file("moved.sql", "\239\187\191-- sqlquery: dgsql_dev/icsMaster\r\n\239\187\191-- master\r\nselect 1")
      eq({ "icsMaster" }, (target.resolve_databases(path, conn("crocus_dev"), CONNS)))
      os.remove(path)
    end
  )
  it("базы нет и там — отказ, а не угаданная база", function()
    local target = setup()
    local path = file("bare.sql", "-- sqlquery: dgsql_dev/icsMaster\nselect 1")
    local dbs, how = target.resolve_databases(path, conn("crocus_dev"), CONNS)
    eq({}, dbs)
    t.truthy(how:find("первой строкой Alter-файла", 1, true), how)
    os.remove(path)
  end)
end)
