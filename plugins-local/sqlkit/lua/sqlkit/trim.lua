-- Хвостовые пробелы и табы перед записью .sql (зовёт lua/config/autocmds.lua).
--
-- Только в изменённых строках: резать весь файл значило переписывать при каждом сохранении
-- тысячи старых строк — лишний diff, а внутри многострочного литерала ещё и другое
-- значение. «Изменённые» — по сравнению с файлом на диске, а не с git: это синхронно и не
-- зависит от gitsigns, чьи данные к моменту записи могут отставать.

local token = require("sqlkit.token")

local M = {}

local BOM = "\239\187\191"

local function has_tail(line)
  local b = line:byte(-1)
  return b == 32 or b == 9
end

---Строки, которые кончаются посреди строкового литерала: он начат на них или выше, а
---закрывается ниже (или не закрыт вовсе).
---@return table<integer, boolean>
local function inside_string(lines)
  local inside = {}
  for _, rec in ipairs(token.tokenize(table.concat(lines, "\n"), 8)) do
    for _, tk in ipairs(rec.toks) do
      if tk.k == "string" then
        local _, newlines = tk.s:gsub("\n", "")
        local _, quotes = tk.s:gsub("'", "")
        -- незакрытый литерал тянется до конца файла — и последняя строка внутри него
        local last = tk.l + newlines - (quotes % 2 == 0 and 1 or 0)
        for l = tk.l, last do
          inside[l] = true
        end
      end
    end
  end
  return inside
end

---Номера изменённых строк; old = nil — все.
local function changed(old, new)
  local out = {}
  if not old then
    for l = 1, #new do
      out[#out + 1] = l
    end
    return out
  end
  local function text(lines)
    return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
  end
  for _, hunk in ipairs(vim.text.diff(text(old), text(new), { result_type = "indices" })) do
    local start, count = hunk[3], hunk[4]
    for l = start, start + count - 1 do
      out[#out + 1] = l
    end
  end
  return out
end

---Номера строк new (с 1), где хвостовые пробелы надо срезать.
---@param old string[]? строки с диска; nil — файла ещё нет
---@param new string[] строки буфера
---@return integer[]
function M.lines(old, new)
  local out = vim.tbl_filter(function(l)
    return has_tail(new[l])
  end, changed(old, new))
  -- разбор на токены — только когда есть что резать: почти всегда нечего, а файлы
  -- бывают большие
  if #out == 0 then
    return out
  end
  local inside = inside_string(new)
  return vim.tbl_filter(function(l)
    return not inside[l]
  end, out)
end

---BOM первой строки для сравнения не в счёт: nvim снимает его не всегда (второй BOM
---остаётся в тексте), а на пробелы в конце строк он не влияет.
local function without_bom(lines)
  if lines[1] then
    lines[1] = lines[1]:gsub("^" .. BOM, ""):gsub("^" .. BOM, "")
  end
  return lines
end

---Файл буфера на диске в том же виде, что строки буфера: utf-8, без \r и BOM.
---@return boolean ok false — файл есть, но прочитать его не вышло
---@return string[]? lines nil — файла ещё нет
local function disk_lines(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  local stat, err = vim.uv.fs_stat(path)
  if not stat then
    -- не «нет файла», а, например, отвалившийся диск: считать все строки новыми нельзя
    return (err or ""):find("^ENOENT") ~= nil, nil
  end
  local f = io.open(path, "rb")
  if not f then
    return false
  end
  local data = f:read("*a") or ""
  f:close()
  local encoding = vim.bo[buf].fileencoding
  if encoding ~= "" and encoding ~= "utf-8" then
    data = vim.iconv(data, encoding, "utf-8")
    if not data then
      return false
    end
  end
  local lines = vim.split((data:gsub("\r\n", "\n")), "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  return true, without_bom(lines)
end

---Срезать хвостовые пробелы в изменённых строках буфера. Правятся только сами хвосты,
---чтобы курсор, метки и остальные строки остались на месте.
function M.buffer(buf)
  if not vim.bo[buf].modifiable then
    return
  end
  local ok, old = disk_lines(buf)
  if not ok then
    return
  end
  local new = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for _, l in ipairs(M.lines(old, without_bom(vim.list_extend({}, new)))) do
    local line = new[l]
    local keep = #line
    while keep > 0 and (line:byte(keep) == 32 or line:byte(keep) == 9) do
      keep = keep - 1
    end
    vim.api.nvim_buf_set_text(buf, l - 1, keep, l - 1, #line, {})
  end
end

return M
