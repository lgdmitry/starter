-- Обрезка хвостовых пробелов при сохранении (sqlkit.trim): только в изменённых строках и
-- не внутри строкового литерала.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

local trim = require("sqlkit.trim")

describe("какие строки обрезать", function()
  it("только изменённые", function()
    eq({ 2 }, trim.lines({ "a  ", "b", "c  " }, { "a  ", "bb ", "c  " }))
    eq({}, trim.lines({ "a  ", "c\t" }, { "a  ", "c\t" }))
    eq({}, trim.lines({ "a  ", "c  " }, { "a  ", "new", "c  " }), "соседи вставленной")
    eq({ 2, 3 }, trim.lines({ "a  ", "c  " }, { "a  ", "x ", "y\t \t", "c  " }))
    eq({}, trim.lines({ "a  ", "b  ", "c  " }, { "a  ", "c  " }), "удаление")
  end)
  it("нового файла — все", function()
    eq({ 1, 3 }, trim.lines(nil, { "a ", "b", "\t" }))
  end)
  it("строка, кончающаяся внутри литерала, не трогается", function()
    eq(
      { 3, 4 },
      trim.lines(nil, {
        "set @a = 'first  ",
        "  it''s second  ",
        "last  ' + @b  ",
        "select 1  ",
      })
    )
    eq({ 3 }, trim.lines(nil, { "set @a = N'x  ", "", "'  " }))
  end)
  it("незакрытый литерал — ничего до конца файла", function()
    eq({ 1 }, trim.lines(nil, { "select 1 ", "set @a = 'x ", "tail " }))
    eq({ 1 }, trim.lines(nil, { "select 1 ", "set @a = ' " }))
  end)
  it("комментарии и имена в кавычках — не литералы", function()
    eq({ 1, 2, 3, 4 }, trim.lines(nil, { "-- it's  ", "/* 'a  ", "b' */  ", "select [a'b]  " }))
  end)
  it("длинный прогон пробелов посреди строки не подвешивает", function()
    local line = "a" .. string.rep(" ", 100000) .. "b"
    local start = vim.uv.hrtime()
    eq({}, trim.lines(nil, { line }))
    t.truthy((vim.uv.hrtime() - start) / 1e9 < 1, "время")
  end)
end)

---Файл с такими байтами, открытый в буфере (cmd — как открыть).
local function open(bytes, cmd)
  local path = vim.fs.normalize(vim.fn.tempname()) .. ".sql"
  if bytes then
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
  end
  vim.cmd("silent! %bwipeout!")
  vim.cmd("silent " .. (cmd or "edit") .. " " .. vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

describe("буфер", function()
  it("CRLF и BOM на диске не делают строки изменёнными", function()
    local buf = open("\239\187\191select 1  \r\nselect 2  \r\nselect 3  \r\n")
    vim.bo[buf].fileformat = "dos"
    eq({ "select 1  ", "select 2  ", "select 3  " }, lines(buf))
    trim.buffer(buf)
    eq({ "select 1  ", "select 2  ", "select 3  " }, lines(buf))
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "select 22  " })
    trim.buffer(buf)
    eq({ "select 1  ", "select 22", "select 3  " }, lines(buf))
  end)
  it("BOM, оставшийся в тексте буфера", function()
    local buf = open("\239\187\191\239\187\191select 1  \nselect 2\n")
    trim.buffer(buf)
    t.truthy(lines(buf)[1]:find("select 1  $"), lines(buf)[1])
  end)
  it("utf-16: неизменённые строки не считаются изменёнными", function()
    for _, order in ipairs({ "le", "be" }) do
      local bom = order == "le" and "\255\254" or "\254\255"
      local buf = open(bom .. vim.iconv("select 'я'  \r\nselect 2  \r\n", "utf-8", "utf-16" .. order))
      vim.bo[buf].fileformat = "dos"
      eq({ "select 'я'  ", "select 2  " }, lines(buf), order)
      vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "select 22  " })
      trim.buffer(buf)
      eq({ "select 'я'  ", "select 22" }, lines(buf), order)
    end
  end)
  it("cp1251", function()
    -- «Привет» в cp1251
    local word = "\207\240\232\226\229\242"
    local buf = open("-- " .. word .. "  \r\nselect 1  \r\n", "edit ++enc=cp1251 ++ff=dos")
    eq("-- Привет  ", lines(buf)[1])
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "select 2  " })
    trim.buffer(buf)
    eq({ "-- Привет  ", "select 2" }, lines(buf))
  end)
  it("литерал на несколько строк; курсор и метки на месте", function()
    local buf = open("select 1  \nset @a = 'x  \ny'  \nselect 4  \n")
    vim.api.nvim_buf_set_lines(buf, 1, 3, false, { "set @a = 'xx  ", "yy'  " })
    vim.api.nvim_win_set_cursor(0, { 4, 3 })
    vim.api.nvim_buf_set_mark(buf, "a", 3, 1, {})
    trim.buffer(buf)
    eq({ "select 1  ", "set @a = 'xx  ", "yy'", "select 4  " }, lines(buf))
    eq({ 4, 3 }, vim.api.nvim_win_get_cursor(0))
    eq({ 3, 1 }, vim.api.nvim_buf_get_mark(buf, "a"))
  end)
  it("нового файла ещё нет на диске — обрезаются все", function()
    local buf = open(nil)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1  ", "select 2\t" })
    trim.buffer(buf)
    eq({ "select 1", "select 2" }, lines(buf))
  end)
  it("пустой файл на диске", function()
    local buf = open("")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select 1  " })
    trim.buffer(buf)
    eq({ "select 1" }, lines(buf))
  end)
end)
