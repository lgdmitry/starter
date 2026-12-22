-- :SqlLintStd — внешний линтер скилла mssql-repo-skills:sql-standards (tools/lint_sql.py).
--
-- Дополняет sqlkit.lint, не заменяет его: lint_sql.py читает файл с диска и git, а не буфер,
-- и печатает только «файл:строка: якорь текст» — без колонок и severity. Зато у него
-- ~85 правил, включая файловые (BOM/CRLF, GRANT, OptionsDB, шапка Desc, _TAB/_FK/Alter),
-- которых у нас нет. Поэтому он запускается асинхронно после записи файла, а находки,
-- которые sqlkit.lint или :SqlFormat уже дают сами, отбрасываются — иначе одна и та же
-- строка подчёркнута дважды.
--
-- Скрипт лежит вне конфига (репозиторий скиллов), путь — vim.g.sqlkit_lint_sql; нет
-- скрипта или python — молча ничего не делаем.

local M = {}

local ns = vim.api.nvim_create_namespace("sqllint_std")

local DEFAULT_SCRIPT =
  "X:/Git/Dev/ClaudeSkillsMarketplace/plugins/mssql-repo-skills/skills/sql-standards/tools/lint_sql.py"

---Якоря, которые уже закрыты у нас. Свои правила sqlkit.lint — те же якоря, гигиена у
---lint_sql.py названа иначе (H1/H2 = наш A2, H3 = A6, H4 = B1). Остальное — то, что
---чинит :SqlFormat (регистр, пробелы, запятые, UNION) и о чём sqlkit.lint сообщает
---находкой SqlFormat.
local COVERED = {}
for code in
  ([[S1 S3 S4 S7 S8 S9 S10 S12 S20 S22 S24 S29 S32 S33 S34 S42 S43 S51 S52 S54 S55 S64 S65 S67 S69
     P14 P16 H1 H2 H3 H4
     S5 S6 S6a S35 S37 S38 S66]]):gmatch("%S+")
do
  COVERED[code] = true
end
M.COVERED = COVERED

---Разобрать stdout lint_sql.py в диагностики vim.diagnostic. Строки — с 0.
---@param stdout string
---@param lines string[] строки буфера: чтобы подчеркнуть строку по тексту, а не целиком с отступом
---@param covered? table<string, boolean>
---@return table[]
function M.parse(stdout, lines, covered)
  covered = covered or COVERED
  local out = {}
  for row in vim.gsplit(stdout or "", "\r?\n") do
    -- путь может быть абсолютным с «C:», поэтому нежадно до первого «:<число>: »
    local ln, code, msg = row:match("^.-:(%d+): (%S+) (.*)$")
    if ln and not covered[code] then
      local l = math.min(tonumber(ln), math.max(#lines, 1))
      local line = lines[l] or ""
      out[#out + 1] = {
        lnum = l - 1,
        col = #line:match("^%s*"),
        end_lnum = l - 1,
        end_col = #line,
        code = code,
        message = code .. ": " .. msg,
        severity = vim.diagnostic.severity.WARN,
        source = "lint_sql",
      }
    end
  end
  return out
end

local jobs = {}

-- Скрипт лежит на сетевом диске, и синхронная проверка без сети вешала бы редактор на
-- каждом сохранении. Асинхронная идёт в пуле libuv, а в нём четыре потока: зависшие
-- проверки забили бы его весь. Поэтому — не больше одной за раз; сохранения, пришедшие,
-- пока она идёт, ждут того же ответа, на буфер — только последнее.
local waiting = {}
local checking = false

local function start(buf, req)
  if jobs[buf] then
    pcall(jobs[buf].kill, jobs[buf], 15)
  end
  local cmd = { req.python, req.script }
  if req.all then
    cmd[#cmd + 1] = "--all-lines"
  end
  cmd[#cmd + 1] = vim.fs.basename(req.name)
  local job
  job = vim.system(
    cmd,
    { cwd = vim.fs.dirname(req.name), text = true },
    vim.schedule_wrap(function(r)
      if jobs[buf] == job then
        jobs[buf] = nil
      end
      -- 0 — чисто, 1 — есть находки, 2 / сигнал — ошибка запуска или git: не трогаем
      -- прежнюю диагностику. Буфер правили после сохранения — номера строк уже врут.
      if (r.code ~= 0 and r.code ~= 1) or not vim.api.nvim_buf_is_valid(buf) or vim.b[buf].changedtick ~= req.tick then
        return
      end
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.diagnostic.set(ns, buf, M.parse(r.stdout, lines))
    end)
  )
  jobs[buf] = job
end

local function check(script)
  checking = true
  vim.uv.fs_stat(script, function(_, stat)
    -- колбэк libuv: API редактора отсюда звать нельзя
    vim.schedule(function()
      local reqs = waiting
      waiting, checking = {}, false
      if not (stat and stat.type == "file") then
        return
      end
      for buf, req in pairs(reqs) do
        if vim.api.nvim_buf_is_loaded(buf) then
          start(buf, req)
        end
      end
    end)
  end)
end

---Запустить lint_sql.py по файлу буфера.
---@param buf integer
---@param all? boolean все строки, а не изменённые относительно HEAD
function M.run(buf, all)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].filetype ~= "sql" then
    return
  end
  local script = vim.g.sqlkit_lint_sql or DEFAULT_SCRIPT
  local python = vim.g.sqlkit_python or "python"
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or vim.fn.executable(python) ~= 1 then
    return
  end
  waiting[buf] = { script = script, python = python, name = name, all = all, tick = vim.b[buf].changedtick }
  if not checking then
    check(script)
  end
end

function M.setup()
  vim.api.nvim_create_user_command("SqlLintStd", function(o)
    M.run(0, o.bang)
  end, {
    bang = true,
    desc = "lint_sql.py скилла sql-standards по сохранённому файлу: изменённые строки, ! — весь файл",
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = vim.api.nvim_create_augroup("sqllint_std", { clear = true }),
    pattern = "*.sql",
    desc = "lint_sql.py после записи",
    callback = function(ev)
      -- разовый запрос mssql — не код репозитория (см. lint_edited в sqlkit.lint)
      if not vim.b[ev.buf].sqlquery then
        M.run(ev.buf)
      end
    end,
  })
end

return M
