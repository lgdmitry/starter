-- Выкладка коммита (mssql.deploy.commit_objects): что берём и в каком порядке.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

describe("commit_objects", function()
  it(
    "оставляет только объекты с кодом и ставит их в порядке видов",
    function()
      eq(
        {
          "ics_ua97/a_VIW.sql",
          "Common/IcsAPI/ic7_GetObjectID_FNC.sql",
          "icsMaster/c_TRG.sql",
          "icsMaster/b_TRG.sql",
          "ics_ua97/d_PRC.sql",
        },
        require("mssql.deploy").commit_objects({
          "ics_ua97/d_PRC.sql",
          "Alter/Alter_2610/261015_x.sql",
          "icsMaster/c_TRG.sql",
          "ics_ua97/a_VIW.sql",
          "icsMaster/b_TRG.sql",
          "Common/IcsAPI/ic7_GetObjectID_FNC.sql",
          "icsMaster/Tab_TAB.sql",
        })
      )
    end
  )
  it("суффикс в верхнем регистре тоже берётся", function()
    eq(
      { "icsMaster/bkCurrencySvr_TRG.SQL" },
      require("mssql.deploy").commit_objects({ "icsMaster/bkCurrencySvr_TRG.SQL", "x/y_TAB.sql" })
    )
  end)
  it("внутри вида сохраняется порядок git", function()
    eq({ "z_PRC.sql", "a_PRC.sql" }, require("mssql.deploy").commit_objects({ "z_PRC.sql", "a_PRC.sql" }))
  end)
  it(
    "IP-процедуры идут первыми среди _PRC, внутри групп — порядок git",
    function()
      eq(
        {
          "icsMaster/x_IPDel_PRC.sql",
          "icsMaster/x_IPGet_PRC.sql",
          "ics_ua97/ic_IPgetProfileName_PRC.sql",
          "ics_ua97/a_PRC.sql",
          "ics_ua97/TCPIPForCirpack_PRC.sql",
        },
        require("mssql.deploy").commit_objects({
          "ics_ua97/a_PRC.sql",
          "icsMaster/x_IPDel_PRC.sql",
          "ics_ua97/TCPIPForCirpack_PRC.sql",
          "icsMaster/x_IPGet_PRC.sql",
          "ics_ua97/ic_IPgetProfileName_PRC.sql",
        })
      )
    end
  )
  it("IP-процедуры идут после VIW и TRG", function()
    eq({
      "a/v_VIW.sql",
      "a/t_TRG.sql",
      "a/x_IPGet_PRC.sql",
      "a/p_PRC.sql",
    }, require("mssql.deploy").commit_objects({ "a/p_PRC.sql", "a/x_IPGet_PRC.sql", "a/t_TRG.sql", "a/v_VIW.sql" }))
  end)
  it("коммит без нужных видов — пустой список", function()
    eq({}, require("mssql.deploy").commit_objects({ "Alter/Alter_2610/261015_x.sql" }))
  end)
end)

describe("порядок внутри первой группы", function()
  local function order(files)
    local names = {}
    for i, f in ipairs(files) do
      names[i] = f[1]
    end
    return require("mssql.deploy").commit_objects(names, function(name)
      for _, f in ipairs(files) do
        if f[1] == name then
          return f[2]
        end
      end
    end)
  end

  it("FNC, _FN и VIW — одной группой раньше TRG и PRC", function()
    eq(
      { "a/f_FNC.sql", "a/v_VIW.sql", "a/g_FN.sql", "a/t_TRG.sql", "a/p_PRC.sql" },
      order({
        { "a/p_PRC.sql", "" },
        { "a/t_TRG.sql", "" },
        { "a/f_FNC.sql", "" },
        { "a/v_VIW.sql", "" },
        { "a/g_FN.sql", "" },
      })
    )
  end)
  it(
    "упомянутый объект идёт раньше, регистр и скобки не важны",
    function()
      eq(
        { "a/fnBase_FNC.sql", "a/vMid_VIW.sql", "a/vTop_VIW.sql" },
        order({
          { "a/vTop_VIW.sql", "\239\187\191create view dbo.vTop as select * from dbo.[VMID]" },
          { "a/vMid_VIW.sql", "create view dbo.vMid as select dbo.fnbase(1) x" },
          { "a/fnBase_FNC.sql", "create function dbo.fnBase(@a int) returns int as begin return 1 end" },
        })
      )
    end
  )
  it(
    "комментарии, строки и часть слова — не упоминание; цикл — порядок git",
    function()
      eq(
        { "a/x_VIW.sql", "a/y_VIW.sql" },
        order({
          { "a/x_VIW.sql", "-- y\n/* y */ select 'y', N'y', yy from t" },
          { "a/y_VIW.sql", "select 1" },
        })
      )
      eq(
        { "a/c_VIW.sql", "a/a_VIW.sql", "a/b_VIW.sql" },
        order({
          { "a/c_VIW.sql", "select 1" },
          { "a/a_VIW.sql", "select * from b" },
          { "a/b_VIW.sql", "select * from a" },
        })
      )
    end
  )
  it("процедуры по упоминаниям не переставляются", function()
    eq({ "a/p_PRC.sql", "a/q_PRC.sql" }, order({ { "a/p_PRC.sql", "exec q" }, { "a/q_PRC.sql", "" } }))
  end)
end)

describe("deploy_commit", function()
  local root = t.repo({ name = "commits", files = {} })
  vim.fn.delete(root .. "/.git", "rf")

  local function git(...)
    local cmd = { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.autocrlf=false" }
    local res = vim.system(vim.list_extend(cmd, { ... }), { text = true }):wait()
    assert(res.code == 0, res.stderr)
    return vim.trim(res.stdout)
  end
  local function commit(files)
    for _, name in ipairs(files) do
      vim.fn.mkdir(vim.fs.dirname(root .. "/" .. name), "p")
      vim.fn.writefile({ "select '" .. name .. "'" }, root .. "/" .. name)
    end
    git("add", "-A")
    git("commit", "-q", "-m", "c")
  end

  git("init", "-q", "-b", "main")
  commit({ "readme.md", "ics_ua97/first_PRC.sql" })
  git("tag", "first")
  commit({ "ics_ua97/p_PRC.sql", "ics_ua97/T_TAB.sql", "ics_ua97/T_FK.sql", "Alter/1.sql" })
  git("tag", "mixed")
  commit({ "ics_ua97/only_TAB.sql" })
  git("tag", "tables")
  git("checkout", "-q", "-b", "side")
  commit({ "ics_ua97/s_PRC.sql" })
  git("checkout", "-q", "main")
  git("merge", "-q", "--no-ff", "-m", "m", "side")

  local function run(rev)
    vim.cmd("silent! only")
    vim.cmd("enew!")
    local sql = t.fresh()
    local notes, files = {}, nil
    sql.ensure = function()
      return true
    end
    sql.notify = function(msg, level)
      notes[#notes + 1] = { msg = msg, level = level }
    end
    local deploy = require("mssql.deploy")
    deploy.deploy_files = function(list)
      files = vim.tbl_map(vim.fs.basename, list)
    end
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(vim.fn.fnameescape(root))
    local ok, err = pcall(deploy.deploy_commit, { fargs = { rev }, bang = false })
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    assert(ok, err)
    return files, notes
  end

  it("про остальные файлы — одно предупреждение с именами", function()
    local files, notes = run("mixed")
    eq({ "p_PRC.sql" }, files)
    eq(1, #notes)
    eq(vim.log.levels.WARN, notes[1].level)
    for _, name in ipairs({ "ics_ua97/T_TAB.sql", "ics_ua97/T_FK.sql", "Alter/1.sql" }) do
      t.truthy(notes[1].msg:find(name, 1, true), notes[1].msg)
    end
  end)
  it("выкладывать нечего — тоже с именами и одним сообщением", function()
    local files, notes = run("tables")
    eq(nil, files)
    eq(1, #notes)
    t.truthy(notes[1].msg:find("ics_ua97/only_TAB.sql", 1, true), notes[1].msg)
  end)
  it("первый коммит репозитория — тоже со своими файлами", function()
    local files = run("first")
    eq({ "first_PRC.sql" }, files)
  end)
  it("слияние названо слиянием", function()
    local files, notes = run("HEAD")
    eq(nil, files)
    eq(1, #notes)
    t.truthy(notes[1].msg:find("слияни", 1, true), notes[1].msg)
    t.truthy(notes[1].msg:find(":SqlDeployCommit <коммит>", 1, true), notes[1].msg)
  end)
end)
