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
