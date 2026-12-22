-- Линтер (sqlkit.lint): нарушения — примеры «Заборонено» из tsql-style.md, чистое —
-- «Правильно» оттуда же.

local t = require("helpers")
local describe, it, eq, truthy = t.describe, t.it, t.eq, t.truthy

local lint = require("sqlkit.lint")

-- Гигиена (A2 / A6 / B1) срабатывает почти на любом обрывке процедуры — в примерах
-- других правил переменные объявлены и не используются. Её проверяет hygiene().
local HYGIENE = { A2 = true, A6 = true, B1 = true }

---Находки как «строка:код» (строки с 1) — читать проще, чем таблицы.
local function found(src, only_hygiene)
  local out = {}
  for _, d in ipairs(lint.check(vim.split(src, "\n", { plain = true }))) do
    if (HYGIENE[d.code] or false) == (only_hygiene or false) then
      out[#out + 1] = (d.lnum + 1) .. ":" .. d.code
    end
  end
  return out
end

local function hygiene(src)
  return found(src, true)
end

local function src(lines)
  return table.concat(lines, "\n")
end

describe("токенные правила", function()
  it("S3: * вместо колонок, COUNT(*); умножение — можно", function()
    eq(
      { "1:S3", "2:S3", "3:S3" },
      found(src({ "select * from T", "select t.* from T t", "set @n = (select COUNT(*) from T)" }))
    )
    eq({}, found("set @a = @b * 2 + (@c) * 3"))
  end)
  it("S4: курсор", function()
    eq({ "1:S4" }, found("declare c cursor local fast_forward for select a from T"))
    eq({ "1:S4" }, found("declare @c cursor"))
  end)
  it("S20: CAST / TRY_CAST", function()
    eq({ "1:S20", "1:S20" }, found("set @d = CAST(@x as date) + TRY_CAST(@y as int)"))
    eq({}, found("set @d = CONVERT(date, @x)"))
  end)
  it("S43: LTRIM(RTRIM()) в любом порядке", function()
    eq({ "1:S43", "2:S43" }, found(src({ "set @a = NULLIF(LTRIM(RTRIM(@a)), '')", "set @b = rtrim(ltrim(@b))" })))
    eq({}, found("set @a = LTRIM(@a) + TRIM(@b)"))
  end)
  it("S8: select into #, но не insert into # / output into #", function()
    eq({ "2:S8" }, found(src({ "select", "  dcID into #TmpDocs", "from T" })))
    eq(
      {},
      found(src({
        "insert into #TmpDocs (dcID) select dcID from T",
        "update T set a = 1 output inserted.a into #TmpA (a)",
        "merge into #T t using S s on t.a = s.a when matched then delete;",
      }))
    )
  end)
  it("S42: COALESCE с двумя аргументами", function()
    eq({ "1:S42" }, found("set @a = COALESCE(@b, CONVERT(int, @c))"))
    eq({}, found("set @a = COALESCE(@b, @c, 0)"))
  end)
  it("S33: сокращённая часть даты", function()
    eq({ "1:S33", "1:S33" }, found("if DATEDIFF(dd, @a, @b) = 5 and DATEADD(mm, 1, @c) > @d"))
    eq({}, found("if DATEDIFF(day, @a, @b) = 5 and DATEADD(month, 1, @c) > @d"))
  end)
  it("S29: exists и скобка", function()
    eq(
      { "1:S29", "5:S29" },
      found(
        src({ "if not exists(select 1 from T)", "begin", "  RETURN -1", "end", "if exists", "  (select 1 from T)" })
      )
    )
    eq({}, found(src({ "if not exists (", "  select 1", "  from T)" })))
  end)
  it("S1: таб — одна находка на строку", function()
    eq({ "1:S1", "2:S1" }, found("\tselect\t1\n  select 2\t-- x"))
    eq({}, found("set @s = 'a\tb'"))
  end)
end)

describe("S10: from — одна таблица", function()
  it(
    "запятая между источниками в from — нарушение, в том числе на новой строке",
    function()
      eq({ "1:S10" }, found("select a.ID from A a, B b"))
      eq({ "3:S10" }, found(src({ "select a.ID", "from A a", "  ,B b" })))
    end
  )
  it(
    "запятая в аргументах функции и в derived table, join, следующая инструкция — чисто",
    function()
      eq({}, found("select dbo.f(a, b) from A a join B b on b.ID = a.ID"))
      eq({}, found(src({ "select t.a", "from (select a, b from T) t", "  join S s on s.a = t.a" })))
      eq({}, found(src({ "select a", "from A a", "set @x = 1, @y = 2" })))
    end
  )
  it(
    "from команды restore и fetch — не запрос; следующий select обрывает список",
    function()
      eq({}, found(src({ "restore database X", "FROM  DISK = N'a.bak'", "  with move N'd' to N'e', stats = 10" })))
      eq({}, found("fetch next from c into @a, @b"))
      eq({}, found(src({ "select a from #T", "", "select", "   i = ROW_NUMBER() over(order by t.a)," })))
    end
  )
  it("update … from и подзапрос в скобках — проверяются", function()
    eq({ "1:S10" }, found("update t set a = 1 from A a, B b where a.ID = b.ID"))
    eq({ "1:S10" }, found("set @x = (select a.ID from A a, B b)"))
  end)
end)

describe("S67: RAISERROR с текстом", function()
  it(
    "текст в строке — нарушение, в том числе N'…' и без пробелов",
    function()
      eq({ "1:S67" }, found("RAISERROR('Документ не найден', 16, 10) WITH SETERROR"))
      eq({ "1:S67" }, found("raiserror(N'x', 16, 10)"))
    end
  )
  it("код, переменная — чисто", function()
    eq({}, found("RAISERROR(60002, 16, 10, '@dcID') WITH SETERROR"))
    eq({}, found("RAISERROR(@msg, 16, 10)"))
  end)
end)

describe("S69: Author / Last в заголовке", function()
  it("строки Author / Last в /* */ — нарушение на каждой строке", function()
    eq({ "3:S69", "4:S69" }, found(src({ "/*", " Desc : x", " Author : Ivanov", " Last : 2026", "*/", "select 1" })))
  end)
  it("строка-комментарий --, другие поля — чисто", function()
    eq({}, found("-- Author : Ivanov\nselect 1"))
    eq({}, found(src({ "/*", " Desc : x", " Author Ivanov", "*/", "select 1" })))
  end)
end)

describe("S52: case в одну строку", function()
  it("однострочный — нарушение, многострочный — нет", function()
    eq({ "1:S52" }, found("set @t = case when @a = 1 then 1 else 0 end"))
    eq({}, found(src({ "set @t =", "  case", "    when @a = 1 then 1", "    else 0", "  end" })))
  end)
end)

describe("S54: begin / end else", function()
  it("begin в строке с if, end и else порознь", function()
    eq(
      { "1:S54", "3:S54" },
      found(src({ "if @a is NULL begin", "  set @b = 1", "end else begin", "  set @b = 2", "end" }))
    )
    eq(
      { "5:S54" },
      found(src({ "if @a is NULL", "begin", "  set @b = 1", "end", "else", "begin", "  set @b = 2", "end" }))
    )
  end)
  it("правильная разметка, AS BEGIN, BEGIN TRAN, else у case — чисто", function()
    eq(
      {},
      found(src({
        "CREATE PROCEDURE dbo.x AS BEGIN",
        "  BEGIN TRAN",
        "  if @a is NULL",
        "  begin",
        "    set @b =",
        "      case",
        "        when @c = 1 then",
        "          case",
        "            when @d = 1 then 1",
        "            else 2",
        "          end",
        "        else 3",
        "      end",
        "  end else",
        "  begin",
        "    set @b = 2",
        "  end",
        "  COMMIT TRAN",
        "END",
      }))
    )
  end)
end)

describe("S12: вызов процедуры", function()
  it("позиционные параметры и несколько на строке", function()
    eq({ "1:S12", "1:S12", "1:S12" }, found("exec SampleProc Value1, NULL, @v out"))
    eq({ "1:S12" }, found("exec dbo.SampleProc @a = 1, @b = 2"))
  end)
  it("выражение в значении", function()
    eq(
      { "2:S12", "3:S12", "4:S12" },
      found(src({
        "exec @RetCode = bk7_IPInsProvodkaWorking",
        "   @opSum  = -@OLD_opSum",
        "  ,@Date = DATEADD(day, 1, @Date)",
        "  ,@Sum = @a + @b",
        "  ,@Name = @n",
        "if @@ERROR <> 0 or @RetCode <> 0",
      }))
    )
  end)
  it("правильный вызов, sp_executesql, exec (@sql) — чисто", function()
    eq(
      {},
      found(src({
        "exec @ret = SampleProc",
        "   @Param1 = @Value1",
        "  ,@Param2 = -1",
        "  ,@Param3 = N'x'",
        "  ,@Param4 = NULL",
        "  ,@Param5 = @Value3 out",
        "if @@ERROR <> 0 or @ret <> 0",
        "begin",
        "  RETURN -1",
        "end",
        "exec sp_ExecuteSQL",
        "   @Sql",
        "  ,N'@PeriodStart date'",
        "  ,@PeriodStart = @PeriodStart",
        "exec (@sql)",
        "exec @sql",
        "GRANT EXEC ON dbo.SampleProc TO gn_DBO",
      }))
    )
  end)
end)

describe("позиции", function()
  it(
    "колонка и конец — по токену, после многострочного комментария тоже",
    function()
      local d = lint.check({ "/* a", "b */ set @d = CAST(@x as date)" })[1]
      eq({ 1, 14, 1, 18, "S20: CONVERT() вместо CAST()" }, { d.lnum, d.col, d.end_lnum, d.end_col, d.message })
    end
  )
end)

---Процедура вокруг тела: структурные правила про «начало / конец процедуры» работают
---только внутри CREATE PROCEDURE.
local function proc(body, name)
  local out = { "CREATE PROCEDURE dbo." .. (name or "em_InsX"), "AS BEGIN" }
  vim.list_extend(out, body)
  out[#out + 1] = "END"
  return table.concat(out, "\n")
end

describe("структурные правила — уровень HINT", function()
  it("токенные — WARN, структурные — HINT", function()
    local d = lint.check({ "set @a = CAST(@b as int)", "if @a = 1", "  set @b = 2" })
    eq({ "S20", vim.diagnostic.severity.WARN, "S55", vim.diagnostic.severity.HINT }, {
      d[1].code,
      d[1].severity,
      d[2].code,
      d[2].severity,
    })
  end)
end)

describe("S55: тело if / else в begin … end", function()
  it("без begin — нарушение, и else if тоже", function()
    eq(
      { "1:S55", "3:S55", "3:S55", "5:S55" },
      found(src({
        "if @Top is NULL",
        "  set @Rows = @DefaultPage",
        "else if @Top <= 0",
        "  set @Rows = 2147483647",
        "else",
        "  set @Rows = @Top",
      }))
    )
  end)
  it("многострочное условие, case и exists в нём, DROP IF EXISTS — чисто", function()
    eq(
      {},
      found(src({
        "DROP TABLE IF EXISTS #TmpA",
        "if (@a = 1 and @b <> 2)",
        "  or @c =",
        "    case",
        "      when @d = 1 then 1",
        "      else 2",
        "    end",
        "begin",
        "  if not exists (",
        "    select 1",
        "    from T",
        "    where a = @a)",
        "  begin",
        "    set @b = 1",
        "  end else",
        "  begin",
        "    set @b = 2",
        "  end",
        "end",
      }))
    )
  end)
end)

describe("S32: один RETURN 0 в конце", function()
  it("ранний RETURN 0 — нарушение, последний и RETURN -1 — нет", function()
    eq(
      { "7:S32" },
      found(proc({
        "  if @a is NULL",
        "  begin",
        "    RETURN -1",
        "  end",
        "  RETURN 0",
        "  set @b = 1",
        "  --",
        "  RETURN 0",
      }))
    )
  end)
  it("вне процедуры не проверяется", function()
    eq({}, found(src({ "RETURN 0", "set @b = 1" })))
  end)
end)

describe("S9: DROP TABLE IF EXISTS до и после", function()
  it("нет ни до, ни в конце", function()
    eq(
      { "5:S9", "5:S9" },
      found(proc({ "  DROP TABLE IF EXISTS #Other", "  --", "  CREATE TABLE #TmpA (a int)", "  select a from #TmpA" }))
    )
  end)
  it("до и в конце — чисто; вне процедуры — только «до»", function()
    eq(
      {},
      found(proc({
        "  DROP TABLE IF EXISTS #TmpA",
        "  CREATE TABLE #TmpA (a int)",
        "  select a from #TmpA",
        "  DROP TABLE IF EXISTS #TmpA",
      }))
    )
    eq({ "1:S9" }, found(src({ "CREATE TABLE #TmpA (a int)", "select a from #TmpA" })))
  end)
end)

describe("S7: один declare-блок", function()
  it("второй declare и две переменные в строке", function()
    eq(
      { "5:S7", "7:S7" },
      found(proc({ "  declare", "     @a int", "    ,@b int, @c int", "  set @a = 1", "  declare @d int" }))
    )
  end)
  it("столбик и table-переменная с колонками в скобках — чисто", function()
    eq({}, found(proc({ "  declare", "     @a  int", "    ,@t  table (x int, y int)", "  ;", "  set @a = 1" })))
  end)
end)

describe("S34 / S51: проверки ошибок", function()
  it("@@ERROR после вставки во временную таблицу — лишний", function()
    eq(
      { "5:S34" },
      found(src({
        "insert into #TmpDocs (",
        "   dcID",
        ")",
        "select dcID from T",
        "if @@ERROR <> 0",
        "begin",
        "  RETURN -1",
        "end",
      }))
    )
  end)
  it("после insert в постоянную таблицу и после exec — обязателен", function()
    eq(
      { "3:S51", "7:S51", "8:S51" },
      found(proc({
        "  insert into Docs (",
        "     dcID",
        "  )",
        "  values (@dcID)",
        "  exec SampleProc",
        "  exec @ret = SampleProc",
        "     @Param1 = @a",
        "  set @a = 1",
      }))
    )
  end)
  it("правильные проверки — чисто", function()
    eq(
      {},
      found(proc({
        "  insert into Docs (",
        "     dcID",
        "  )",
        "  values (",
        "     @dcID",
        "  )",
        "  if @@ERROR <> 0",
        "  begin",
        "    RAISERROR(60004, 16, 10, 'Docs') WITH SETERROR",
        "    RETURN -1",
        "  end",
        "  exec @ret = SampleProc",
        "     @Param1 = @a",
        "  if @@ERROR <> 0 or @ret <> 0",
        "  begin",
        "    RAISERROR(60003, 16, 10, 'SampleProc') WITH SETERROR",
        "    RETURN -1",
        "  end",
        "  insert into #TmpA (a)",
        "  exec @ret = SampleProc",
        "  if @@ERROR <> 0 or @ret <> 0",
        "  begin",
        "    RETURN -1",
        "  end",
      }))
    )
  end)
end)

describe("S22: повторный вызов функции", function()
  it("второй GETDATE() и dbo.em_GetEmIDByLogin() — нарушение", function()
    eq(
      { "2:S22", "4:S22" },
      found(src({
        "set @CurDate = GETDATE()",
        "update T set EditAt = getdate()",
        "set @CurEmID = dbo.em_GetEmIDByLogin()",
        "set @x = dbo.em_GetEmIDByLogin()",
      }))
    )
  end)
  it(
    "NEWID, ROW_NUMBER() over, функции с аргументами, другой батч — чисто",
    function()
      eq(
        {},
        found(src({
          "select a = NEWID(), b = NEWID(), n = ROW_NUMBER() over (order by x), m = ROW_NUMBER() over (order by y)",
          "set @a = ISNULL(@b, 0) + ISNULL(@b, 0)",
          "set @d = GETDATE()",
          "GO",
          "set @d = GETDATE()",
        }))
      )
    end
  )
end)

describe("S24: Get не сортирует вывод", function()
  it("order by выходного набора в Get — нарушение", function()
    eq({ "7:S24" }, found(proc({ "  select", "     a", "    ,b", "  from T", "  order by a" }, "em_GetX")))
  end)
  it("top, over, присваивание, insert … select, не Get — чисто", function()
    eq(
      {},
      found(proc({
        "  select top 1",
        "    @id = a",
        "  from T",
        "  order by a desc",
        "  select",
        "    @id = a",
        "  from T",
        "  order by a",
        "  insert into #TmpA (a)",
        "  select",
        "    a",
        "  from T",
        "  order by a",
        "  select",
        "     a",
        "    ,n = ROW_NUMBER() over (order by a)",
        "  from T",
      }, "em_GetX"))
    )
    eq({}, found(proc({ "  select", "    a", "  from T", "  order by a" }, "em_InsX")))
  end)
end)

describe("ложные срабатывания с реальных файлов", function()
  it("S51: insert внутри begin try, exec в msdb — без проверки", function()
    eq(
      {},
      found(proc({
        "  begin try",
        "    insert into Docs (dcID)",
        "    values (@dcID)",
        "  end try",
        "  begin catch",
        "    RETURN -1",
        "  end catch",
        "  exec msdb.dbo.sysmail_help_profile_sp",
      }))
    )
  end)
  it("S32: сторож с DROP PROCEDURE после END — не тело", function()
    eq(
      {},
      found(src({
        "CREATE PROCEDURE dbo.x",
        "AS BEGIN",
        "  RETURN 0",
        "END",
        "if not exists (select 1 from T)",
        "begin",
        "  DROP PROCEDURE IF EXISTS x",
        "end",
        "GO",
      }))
    )
  end)
  it(
    "S7: declare @t table — не второй блок, висячая запятая — не две переменные",
    function()
      eq({ "4:S7" }, found(proc({ "  declare @a int,", "    @b int, @c int", "  declare @t table (x int)" })))
    end
  )
  it("S22: GETDATE() в DATEDIFF — замер времени", function()
    eq({}, found(src({ "set @Start = GETDATE()", "set @Sec = DATEDIFF(second, @Start, GETDATE())" })))
  end)
end)

describe("правила скилла 1.5.9", function()
  it("S64: подзапрос в списке select, exists в case — HINT", function()
    local d = lint.check({
      "select",
      "   chtrID   = r.chtrID",
      "  ,PeerEmID = (select top 1 p.emID from chtRoomMembers p where p.chtrID = r.chtrID)",
      "  ,State    =",
      "    case",
      "      when exists (select 1 from M m where m.chtrID = r.chtrID) then 2",
      "      else 0",
      "    end",
      "from chtRooms r",
    })
    eq(
      { "3:S64", "6:S64" },
      vim.tbl_map(function(x)
        return (x.lnum + 1) .. ":" .. x.code
      end, d)
    )
    eq(vim.diagnostic.severity.HINT, d[1].severity)
  end)
  it(
    "S64: присваивание переменной, derived table, apply, exists в where — не в счёт",
    function()
      eq(
        {},
        found(src({
          "set @x = (select COUNT(1) from T)",
          "select @Status = STUFF((select ',' + s.Name from S s FOR XML PATH('')), 1, 1, '')",
          "select top (@Rows)",
          "  t.a",
          "from (",
          "  select",
          "    a",
          "  from T) t",
          "  outer apply (",
          "    select",
          "      b",
          "    from R",
          "    where R.a = t.a) r",
          "where exists (",
          "  select 1",
          "  from Q",
          "  where Q.a = t.a)",
        }))
      )
    end
  )
  it(
    "S65: CREATE TABLE # после проверок — HINT; сразу после declare — чисто",
    function()
      eq(
        { "11:S65" },
        found(proc({
          "  SET NOCOUNT ON",
          "  declare",
          "     @RetCode int",
          "  if @dcID is NULL",
          "  begin",
          "    RAISERROR(60002, 16, 10, '@dcID')",
          "  end",
          "  DROP TABLE IF EXISTS #TmpA",
          "  CREATE TABLE #TmpA (",
          "     a int",
          "  )",
          "  DROP TABLE IF EXISTS #TmpA",
        }))
      )
      eq(
        {},
        found(proc({
          "  SET NOCOUNT ON",
          "  declare",
          "     @RetCode int",
          "  --",
          "  DROP TABLE IF EXISTS #TmpA",
          "  CREATE TABLE #TmpA (",
          "     a int",
          "  )",
          "  DROP TABLE IF EXISTS #TmpB",
          "  CREATE TABLE #TmpB (a int)",
          "  if @dcID is NULL",
          "  begin",
          "    RAISERROR(60002, 16, 10, '@dcID')",
          "  end",
          "  DROP TABLE IF EXISTS #TmpA",
          "  DROP TABLE IF EXISTS #TmpB",
        }))
      )
    end
  )
  it("P16: END тела — без комментария", function()
    eq({ "3:P16" }, found(src({ "CREATE PROCEDURE dbo.em_InsX", "AS BEGIN", "END -- procedure" })))
    eq(
      {},
      found(src({
        "CREATE PROCEDURE dbo.em_InsX",
        "AS BEGIN",
        "  if @a = 1",
        "  begin",
        "    set @a = 2",
        "  end -- a",
        "END",
      }))
    )
  end)
  it("P14: GRANT на IP-объект", function()
    eq({ "1:P14" }, found("GRANT EXEC ON [dbo].[cht_IPGetRooms] TO [gn_DBO]"))
    eq({}, found("GRANT EXEC ON [dbo].[cht_GetRooms] TO [gn_DBO]"))
  end)
end)

describe("имя через точку", function()
  local body = { "  select", "     a", "  from T", "  order by a" }
  local function create(name)
    return found(
      src(vim.list_extend({ "CREATE PROCEDURE " .. name, "AS BEGIN" }, vim.list_extend({}, body))) .. "\nEND"
    )
  end

  it("CREATE PROC: имя процедуры — последняя часть", function()
    eq({ "6:S24" }, create("[dat].[dbo].[em_GetX]"))
    eq({}, create("[x_get].[dbo].[em_InsX]"))
    -- оборванная точка: имя — то, что успели прочитать
    eq({ "7:S24" }, create("dbo.em_GetX.\n(@a int)"))
  end)
  it("GRANT: объект — последняя часть, подчёркивается до неё", function()
    local line = "GRANT EXEC ON [dat].[dbo].[cht_IPGetRooms] TO [gn_DBO]"
    local d = lint.check({ line })[1]
    eq({ "P14", 0, #"GRANT EXEC ON [dat].[dbo].[cht_IPGetRooms]" }, { d.code, d.col, d.end_col })
    eq({}, found("GRANT EXEC ON [x_IPGet].[dbo].[cht_GetRooms] TO [gn_DBO]"))
    eq({ "1:P14" }, found("GRANT EXEC ON dbo.cht_IPGetRooms."))
  end)
  it("EXEC: имя — последняя часть, параметры после него", function()
    eq({ "1:S12" }, found("exec [dat].[dbo].[SampleProc] 1"))
    eq({ "1:S12" }, found("exec dbo.SampleProc. 1"))
    eq({}, found("exec [dat].[dbo].[sp_x] 1"))
    eq({}, found(proc({ "  exec [MSDB].[dbo].[sysmail_x]" })))
    eq({ "3:S51" }, found(proc({ "  exec [dat].[dbo].[SampleProc]" })))
  end)
end)

describe("гигиена переменных (task-blockers §A.2 / §A.6)", function()
  it(
    "A2: не используется, только присваивается, таблица только заполняется; @c — A6",
    function()
      eq(
        { "2:A2", "3:A2", "4:A2", "6:A6" },
        hygiene(src({
          "declare",
          "   @a int",
          "  ,@b int = 0",
          "  ,@t table (ID int)",
          "  ,@c int",
          "insert into @t (ID) select @c",
          "select @b = 1",
        }))
      )
    end
  )
  it("A6: читается, но не присваивается; пустая таблица", function()
    eq(
      { "3:A6", "4:A6" },
      hygiene(src({
        "declare @a int",
        "  ,@t table (ID int)",
        "select x from T where y = @a",
        "select ID from @t",
      }))
    )
  end)
  it(
    "A6: чтение раньше записи — находка на чтении, со строкой записи",
    function()
      local d = lint.check({ "declare @u varchar(10)", "select x from T where URI = @u", "set @u = 'x'", "select @u" })
      eq({ 1, "A6" }, { d[1].lnum, d[1].code })
      truthy(d[1].message:find("строка 3", 1, true), d[1].message)
    end
  )
  it(
    "A6: set @i += 1 без начального значения; isnull(@s + …) в своём присваивании — чисто",
    function()
      eq({ "2:A6" }, hygiene(src({ "declare @i int", "set @i += 1", "select @i" })))
      eq({}, hygiene(src({ "declare @s varchar(max)", "select @s = isnull(@s + ',', '') + Name from T", "select @s" })))
    end
  )
  it(
    "exec: @ret = и out — запись, имя параметра вызываемой — не наше",
    function()
      eq(
        {},
        hygiene(src({
          "declare",
          "   @RetCode int",
          "  ,@dcID int",
          "  ,@Mode int = 1",
          "exec @RetCode = dbo.p",
          "   @dcID = @dcID out",
          "  ,@Mode = @Mode",
          "if @RetCode <> 0 or @dcID is null",
          "  RETURN -1",
        }))
      )
      -- @dcID слева — параметр p: сама переменная не используется
      eq({ "1:A2" }, hygiene(src({ "declare @dcID int", "exec dbo.p @dcID = 5" })))
    end
  )
  it(
    "fetch into через строки, insert / update / delete таблицы-переменной — запись",
    function()
      eq(
        {},
        hygiene(src({
          "declare",
          "   @a int",
          "  ,@b int",
          "  ,@t table (ID int)",
          "  ,@r table (ID int)",
          "fetch next from c into @a",
          "  ,@b",
          "insert @t exec dbo.p",
          "delete from @r where ID = @a + @b",
          "select ID from @t join @r on 1 = 1",
        }))
      )
    end
  )
  it(
    "батчи — отдельно, комментарии и строки — не использование",
    function()
      eq(
        { "1:A2", "4:A6" },
        hygiene(src({
          "declare @a int -- @a",
          "select '@a' /* @a */",
          "GO",
          "select @x",
          "declare @x int",
          "set @x = 1",
          "select @x",
        }))
      )
    end
  )
  it("span — строки батча", function()
    local d = lint.check({ "select 1", "GO", "declare @a int", "select 2" })
    eq({ 3, 4 }, d[1].span)
  end)
end)

describe("гигиена алиасов (task-blockers §B.1)", function()
  it("outer join только в своём ON, inner join без ссылок вовсе", function()
    eq(
      { "3:B1", "4:B1" },
      hygiene(src({
        "select c.Name",
        "from bkContract c",
        "  left join bkProject p on p.prjID = c.prjID",
        "  join bkFirm f on 1 = 1",
      }))
    )
  end)
  it("end от case в начале строки — не конец инструкции", function()
    eq(
      {},
      hygiene(src({
        "declare @a int, @b int",
        "select",
        "   @a = case",
        "          when s.v = 1 then 1",
        "        end",
        "  ,@b = s.ID",
        "from A a",
        "  left join S s on s.ID = a.ID",
        "select @a, @b",
      }))
    )
  end)
  it(
    "однотабличный запрос, цель update / delete, inner join-фильтр — чисто",
    function()
      eq(
        {},
        hygiene(src({
          "select Name from bkContract c where ctrID = 1",
          "update c",
          "set Name = p.Name",
          "from bkContract c",
          "  join bkProject p on p.prjID = c.prjID",
          "delete t from #T t join @d d on d.ID = t.ID",
        }))
      )
    end
  )
  it(
    "подзапрос (y внутри, s — только в ON) и apply — своя область, from A a, B b",
    function()
      eq(
        { "3:B1", "3:B1", "6:B1" },
        hygiene(src({
          "select a.ID",
          "from A a",
          "  left join (select x.ID from X x left join Y y on y.ID = x.ID) s on s.ID = a.ID",
          "  cross apply dbo.f(a.ID) f",
          "where f.v = 1",
          "select a.ID from A a, B b",
        }))
      )
    end
  )
  it(
    "алиас в коррелированном подзапросе и в select следующей строки — использование",
    function()
      eq(
        {},
        hygiene(src({
          "select",
          "   a.ID",
          "  ,b.Name",
          "from A a",
          "  join B b on b.ID = a.ID",
          "where not exists (select 1 from C where C.ID = b.ID)",
        }))
      )
    end
  )
end)

describe("SqlFormat: строки, которые переписал бы форматтер", function()
  local function lines(text)
    return vim.split(text, "\n", { plain = true })
  end
  it("только изменённые строки, с тем, как должно быть", function()
    local d =
      lint.unformatted(lines("RAISERROR(77311,16,10) WITH SETERROR\nset @a=1\nRETURN -1"), { [1] = true, [3] = true })
    eq(1, #d)
    eq({ 0, "SqlFormat: не по стандарту, <leader>df → RAISERROR(77311, 16, 10) WITH SETERROR" }, {
      d[1].lnum,
      d[1].message,
    })
  end)
  it("строка по стандарту — чисто; true — весь файл", function()
    eq({}, lint.unformatted(lines("RAISERROR(77311, 16, 10) WITH SETERROR"), { [1] = true }))
    eq(1, #lint.unformatted(lines("set @a = 1\nset @b=2"), true))
  end)
  it("разница только в количестве пробелов — не находка", function()
    eq({}, lint.unformatted(lines("    set  @a  =   1"), true))
  end)
end)

describe("большие файлы", function()
  it(
    "длинная строка в блочном комментарии не подвешивает разбор",
    function()
      local token = require("sqlkit.token")
      local long = string.rep("x", 50000)
      local text = src({ "/*", "a", long, "b", "*/ select 1", "  from T" })
      local start = vim.uv.hrtime()
      local recs = token.tokenize(text, 8)
      local ms = (vim.uv.hrtime() - start) / 1e6
      truthy(ms < 1000, ("tokenize занял %d мс"):format(ms))
      local sig = token.flatten(recs)
      local got = {}
      for _, tk in ipairs(sig) do
        got[#got + 1] = { tk.s, tk.l, tk.c }
      end
      eq({ { "select", 5, 3 }, { "1", 5, 10 }, { "from", 6, 2 }, { "T", 6, 7 } }, got)
      eq({ 1, 5 }, { recs[1].first, recs[1].last })
    end
  )
  it("width — ширина хвоста после последнего перевода строки", function()
    local token = require("sqlkit.token")
    eq(0, token.width(""))
    eq(3, token.width("abc"))
    eq(0, token.width("abc\n"))
    eq(2, token.width("a\n\nбв"))
    eq(1, token.width("\nz"))
  end)
  it(
    "изменённых строк нет — файл не разбирается, диагностика снята",
    function()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select * from T" })
      vim.bo[buf].filetype = "sql"
      local ns = vim.api.nvim_create_namespace("sqllint")
      vim.diagnostic.set(ns, buf, { { lnum = 0, col = 0, message = "старое" } })
      vim.b[buf].gitsigns_status_dict = {}
      local gitsigns, check = package.loaded.gitsigns, lint.check
      package.loaded.gitsigns = {
        get_hunks = function()
          return {}
        end,
      }
      local parsed = false
      lint.check = function(lines)
        parsed = true
        return check(lines)
      end
      lint.lint(buf)
      package.loaded.gitsigns, lint.check = gitsigns, check
      eq(false, parsed, "разбор")
      eq({}, vim.diagnostic.get(buf, { namespace = ns }))
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  )
end)

describe("когда линтер запускается сам", function()
  ---Открыть временный .sql с подменённым lint.lint; fn(buf, runs, update)
  local function with_file(fn)
    local path = vim.fn.tempname() .. ".sql"
    vim.fn.writefile({ "select 1" }, path)
    local orig, n = lint.lint, 0
    lint.lint = function()
      n = n + 1
    end
    lint.setup()
    vim.cmd.edit(vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = "sql"
    local ok, err = pcall(fn, buf, function()
      return n
    end, function()
      vim.api.nvim_exec_autocmds("User", { pattern = "GitSignsUpdate", data = { buffer = buf } })
    end)
    lint.lint = orig
    vim.api.nvim_create_augroup("sqllint", { clear = true })
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.fn.delete(path)
    if not ok then
      error(err, 0)
    end
  end
  local function change(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 2" })
  end

  it("файл открыли и не правили — молчит", function()
    with_file(function(_, runs, update)
      update()
      vim.api.nvim_exec_autocmds("InsertLeave", {})
      vim.cmd("silent write")
      eq(0, runs())
    end)
  end)
  it("после правки — на обновление gitsigns, и после записи тоже", function()
    with_file(function(buf, runs, update)
      change(buf)
      update()
      eq(1, runs())
      vim.cmd("silent write")
      eq(2, runs())
      update()
      eq(3, runs())
    end)
  end)
  it(
    "правку, которую до записи никто не видел, ловит сама запись",
    function()
      with_file(function(buf, runs)
        change(buf)
        vim.cmd("silent write")
        eq(1, runs())
      end)
    end
  )
  it("перечитанный с диска файл снова не правленый", function()
    with_file(function(buf, runs, update)
      change(buf)
      update()
      vim.cmd("silent edit!")
      update()
      eq(1, runs())
    end)
  end)
  it("запрос mssql — только по :SqlLint", function()
    with_file(function(buf, runs, update)
      vim.b[buf].sqlquery = "file"
      change(buf)
      update()
      vim.cmd("silent write")
      eq(0, runs())
      vim.cmd("SqlLint")
      eq(1, runs())
    end)
  end)
  it(":SqlLint работает и без правки", function()
    with_file(function(_, runs, update)
      vim.cmd("SqlLint")
      eq(1, runs())
      update()
      eq(2, runs())
    end)
  end)
end)

describe("границы пакета", function()
  it("GO 5 и GO с комментарием кончают пакет", function()
    for _, go in ipairs({ "go", "go 5", "GO -- next", "go 2 -- twice" }) do
      eq({ "1:A2" }, hygiene(src({ "declare @a int", go, "set @a = 1", "exec p @x = @a" })), go)
    end
  end)
end)
