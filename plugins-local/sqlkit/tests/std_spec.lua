-- Внешний линтер (sqlkit.std): разбор вывода lint_sql.py и отсев находок, уже закрытых у нас.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

local std = require("sqlkit.std")

describe("std.parse", function()
  local lines = { "select 1", "  exec p @a = 1,", "" }

  it(
    "разбирает строку, код и текст; подчёркивает строку без отступа",
    function()
      local d = std.parse("dir/f_PRC.sql:2: S2 comma at the end\n", lines)
      eq(#d, 1)
      eq(d[1].lnum, 1)
      eq(d[1].col, 2)
      eq(d[1].end_col, #lines[2])
      eq(d[1].message, "S2: comma at the end")
      eq(d[1].source, "lint_sql")
    end
  )

  it("абсолютный путь с диском не ломает разбор", function()
    local d = std.parse("C:/x/f.sql:1: P7 no GRANT\r\n", lines)
    eq(#d, 1)
    eq(d[1].lnum, 0)
    eq(d[1].message, "P7: no GRANT")
  end)

  it("отбрасывает якоря, закрытые sqlkit.lint и SqlFormat", function()
    local d =
      std.parse("f.sql:1: S20 CAST()\nf.sql:1: H1 @x - declared\nf.sql:1: S35 comma\nf.sql:1: P8 no guard\n", lines)
    eq(#d, 1)
    eq(d[1].code, "P8")
  end)

  it("строка за концом буфера прижимается к последней", function()
    local d = std.parse("f.sql:99: P8 x", lines)
    eq(d[1].lnum, 2)
  end)

  it("итоговая строка и пустой вывод — не находки", function()
    eq(#std.parse("", lines), 0)
    eq(#std.parse(nil, lines), 0)
    eq(#std.parse("lint_sql: 1 file(s) checked, 0 finding(s) in 0 file(s)", lines), 0)
  end)
end)

describe("std.run: проверка скрипта на сетевом диске", function()
  local script = "X:/нет/такого/lint_sql.py"

  -- Подмены: к диску не обращаемся, процессов не запускаем
  local function with_fakes(fn)
    local stat, system, g_script, g_python = vim.uv.fs_stat, vim.system, vim.g.sqlkit_lint_sql, vim.g.sqlkit_python
    local stats, jobs, bufs = {}, {}, {}
    vim.g.sqlkit_lint_sql, vim.g.sqlkit_python = script, vim.v.progpath
    vim.uv.fs_stat = function(path, cb)
      stats[#stats + 1] = { path = path, cb = cb }
    end
    vim.system = function(cmd, _, on_exit)
      jobs[#jobs + 1] = { cmd = cmd, exit = on_exit }
      return { kill = function() end }
    end
    local function buffer(name)
      local buf = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_buf_set_name(buf, vim.fn.getcwd() .. "/" .. name)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1" })
      vim.bo[buf].filetype = "sql"
      bufs[#bufs + 1] = buf
      return buf
    end
    -- ответ диска и всё, что отложено на главный цикл
    local function answer(found)
      stats[#stats].cb(not found and "ENOENT" or nil, found and { type = "file" } or nil)
      local done = false
      vim.schedule(function()
        done = true
      end)
      vim.wait(1000, function()
        return done
      end)
    end
    local ok, err = pcall(fn, { stats = stats, jobs = jobs, buffer = buffer, answer = answer })
    vim.uv.fs_stat, vim.system, vim.g.sqlkit_lint_sql, vim.g.sqlkit_python = stat, system, g_script, g_python
    for _, buf in ipairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
    if not ok then
      error(err, 0)
    end
  end

  it("после записи — всё, кроме запросов mssql", function()
    with_fakes(function(f)
      std.setup()
      local query = f.buffer("std_q.sql")
      vim.b[query].sqlquery = "file"
      vim.api.nvim_exec_autocmds("BufWritePost", { buffer = query, group = "sqllint_std" })
      eq(0, #f.stats)
      vim.api.nvim_exec_autocmds("BufWritePost", { buffer = f.buffer("std_a.sql"), group = "sqllint_std" })
      eq(1, #f.stats)
      f.answer(false)
      vim.api.nvim_create_augroup("sqllint_std", { clear = true })
    end)
  end)

  it("скрипт запускается только после ответа диска", function()
    with_fakes(function(f)
      std.run(f.buffer("std_a.sql"))
      eq(1, #f.stats)
      eq(script, f.stats[1].path)
      eq(0, #f.jobs)
      f.answer(true)
      eq(1, #f.jobs)
    end)
  end)

  it(
    "пока проверка идёт, новой нет; на буфер продолжается последнее сохранение",
    function()
      with_fakes(function(f)
        local a, b = f.buffer("std_a.sql"), f.buffer("std_b.sql")
        std.run(a)
        std.run(b)
        std.run(a, true)
        eq(1, #f.stats)
        f.answer(true)
        eq(2, #f.jobs)
        local got = {}
        for _, job in ipairs(f.jobs) do
          got[job.cmd[#job.cmd]] = vim.tbl_contains(job.cmd, "--all-lines")
        end
        eq({ ["std_a.sql"] = true, ["std_b.sql"] = false }, got)
        std.run(a)
        eq(2, #f.stats, "после ответа проверяется заново")
        f.answer(true)
      end)
    end
  )

  it(
    "буфер правили, пока ждали диск, — находки выбрасываются",
    function()
      with_fakes(function(f)
        local buf = f.buffer("std_a.sql")
        std.run(buf)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 2" })
        f.answer(true)
        for _, job in ipairs(f.jobs) do
          job.exit({ code = 1, stdout = "std_a.sql:1: P8 x" })
        end
        vim.wait(50)
        eq(0, #vim.diagnostic.get(buf))
      end)
    end
  )

  it("буфер закрыли, пока ждали диск, — ничего не запускается", function()
    with_fakes(function(f)
      local buf = f.buffer("std_a.sql")
      std.run(buf)
      vim.api.nvim_buf_delete(buf, { force = true })
      f.answer(true)
      eq(0, #f.jobs)
    end)
  end)

  it(
    "скрипта нет — молча, следующее сохранение проверяет снова",
    function()
      with_fakes(function(f)
        local buf = f.buffer("std_a.sql")
        std.run(buf)
        f.answer(false)
        eq(0, #f.jobs)
        std.run(buf)
        eq(2, #f.stats)
        f.answer(false)
      end)
    end
  )
end)
