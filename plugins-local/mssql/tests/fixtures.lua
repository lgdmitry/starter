-- Подставной dgsql для спеков: datagroup-сервер по умолчанию с реестром usBases,
-- биллинг — crocus; icsMaster живёт на обоих. Репозитории создаются один раз на прогон.

local t = require("helpers")

local M = {}

M.SERVERS = {
  dgsql = {
    dbs = { "datagroup", "ics_ua97", "icsMaster", "DEV_NEW", "icsFiles", "DUP_Old_Data" },
    usbases = { datagroup = 0x1000000, ics_ua97 = 0x2000000, DEV_NEW = 0x4000000 },
  },
  -- реестр у crocus свой, и Crocus записан только в нём
  crocus = {
    dbs = { "Crocus", "ServiceControle", "icsMaster" },
    usbases = { Crocus = 0x8000000, icsMaster = 0x20000000 },
  },
  dgsqltest = { dbs = { "datagroup" } },
}
M.CONNS = {
  { name = "crocus_dev", url = "sqlserver://crocus/Crocus" },
  { name = "dgsql_dev", url = "sqlserver://dgsql/datagroup" },
  { name = "dgsql_test", url = "sqlserver://dgsqltest/datagroup" },
}

M.GUARD = [[
if not exists (select 1 from icsMaster.dbo.usBases
                where dbName = DB_NAME() and OptionsDB & %s <> 0)
begin
  DROP PROC dbo.SomeProc
end
go
create procedure dbo.SomeProc as select 1
]]

-- та же конструкция без DROP — условное содержимое, а не «где живёт объект»
M.CONDITIONAL = [[
if not exists (select 1 from icsMaster.dbo.usBases
                where dbName = DB_NAME() and OptionsDB & 0x1000000 <> 0)
begin
  create index ix_x on dbo.tX (a)
end
]]

M.ROOT = t.repo({
  name = "dgsql",
  conventions = {
    defaultServerEnvironment = "default",
    usBases = { topFolderMasks = { Crocus = { environment = "crocus" }, icsMaster = {} } },
  },
  environments = { { name = "default", server = "dgsql" }, { name = "crocus", server = "crocus" } },
  files = {
    ["ics_ua97/a_PRC.sql"] = "select 1",
    ["ics_ua97/bk/b_PRC.sql"] = "select 1",
    ["ics_ua97/idf/i_PRC.sql"] = "select 1",
    ["bk/saft/s_PRC.sql"] = "select 1",
    ["ics_ua97/BillingInBuh/h_PRC.sql"] = "select 1",
    ["ics_ua97/SAP/sap_PRC.sql"] = "select 1",
    ["ics_ua97/g_PRC.sql"] = M.GUARD:format("0x3000000"),
    ["ics_ua97/c_TAB.sql"] = M.CONDITIONAL,
    -- живёт и в datagroup/ics_ua97, и в Crocus (0x8000000)
    ["ics_ua97/bk/both_PRC.sql"] = M.GUARD:format("0xB000000"),
    ["Crocus/d_PRC.sql"] = "select 1",
    ["Crocus/copied_PRC.sql"] = M.GUARD:format("0x3000000"),
    ["ServiceControle/e_PRC.sql"] = "select 1",
    ["DataGroupWebService/Crocus/w_PRC.sql"] = M.GUARD:format("0x8000000"),
    ["icsMaster/f_PRC.sql"] = "select 1",
    -- цель первой строкой важнее правил и не уезжает на второй сервер
    ["icsMaster/pinned.sql"] = "-- sqlquery: dgsql_dev/icsMaster\nselect 1",
    -- Alter/**: база — первой строкой; BOM — как у файлов из настоящего репозитория
    ["Alter/Alter_2609/buh.sql"] = "\239\187\191-- buh\r\n-- виконувати послідовно\r\nselect 1",
    ["Alter/Alter_2609/ua_master.sql"] = "--ua, master\nselect 1",
    ["Alter/Alter_2609/dev_dup.sql"] = "-- dev, DUP_Old_Data\nselect 1",
    ["Alter/Alter_2609/crocus.sql"] = "-- crocus\nselect 1",
    ["Alter/Alter_2609/unknown.sql"] = "--ua, bhh, dev\nselect 1",
    ["Alter/Alter_2609/code.sql"] = "--select * from icsTemp.dbo.x\nselect 1",
    ["Alter/Alter_2609/none.sql"] = "select 1",
  },
})

-- обычный репозиторий: без repo-conventions.json, работают запасные правила
M.PLAIN = t.repo({
  name = "plain",
  files = {
    ["DEV_NEW/x_PRC.sql"] = "select 1",
    ["misc/y.sql"] = "select 1",
    -- разовый скрипт с целью первой строкой (BOM — как бывает у файлов из Windows)
    ["misc/pinned.sql"] = "\239\187\191-- sqlquery: crocus_dev/servicecontrole\r\nselect 1",
    ["misc/typo.sql"] = "-- sqlquery: nope_dev/Crocus\nselect 1",
    ["misc/nodb.sql"] = "-- sqlquery: crocus_dev/ics_ua97\nselect 1",
  },
})

---Файл в UTF-16 с BOM — так сохраняют SSMS и PowerShell. order — "le" или "be".
function M.write_utf16(path, lines, order)
  local text = table.concat(lines, "\r\n") .. "\r\n"
  local f = assert(io.open(path, "wb"))
  f:write(order == "le" and "\255\254" or "\254\255", vim.iconv(text, "utf-8", "utf-16" .. order))
  f:close()
end

---Копия подключения по имени — чтобы тест не испортил общую таблицу.
function M.conn(name)
  for _, c in ipairs(M.CONNS) do
    if c.name == name then
      return vim.deepcopy(c)
    end
  end
end

M.FILE = M.ROOT .. "/ics_ua97/a_PRC.sql"

---ui.select отвечает по очереди из answers (подключения — по имени).
function M.answer(answers)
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

---Слой запросов заново: файл открыт, сервер подставной, команды всех трёх модулей
---заведены. Возвращает mssql.query, журнал, mssql.sections и mssql.export.
function M.setup()
  vim.cmd("silent! only")
  vim.cmd("silent! %bwipeout!")
  -- swap и сессии — свои, временные: чистка запросов смотрит и туда, а на этой машине
  -- там чужое
  local swap = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(swap, "p")
  vim.o.directory = swap .. "//"
  -- папка запросов ищется и по рабочей папке: из настоящего репозитория чистка в спеках
  -- стёрла бы настоящие запросы
  vim.cmd.cd(vim.fn.fnameescape(M.ROOT))
  vim.cmd("silent edit! " .. vim.fn.fnameescape(M.FILE))
  local sql = t.fresh()
  local log = t.stub_sql(sql, M.SERVERS, M.CONNS)
  local q = require("mssql.query")
  q.dir = vim.fs.normalize(vim.fn.tempname()) .. "/sqlquery"
  q.session_dir = vim.fs.normalize(vim.fn.tempname()) .. "/sessions"
  q.setup()
  local sections, export = require("mssql.sections"), require("mssql.export")
  sections.setup()
  export.setup()
  return q, log, sections, export
end

function M.read(path)
  return vim.fn.readfile(path)
end

return M
