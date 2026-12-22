-- :SqlExport / :SqlSave — ответ запроса в файл, а не в окно. Секции и выполнение — те
-- же, что у :SqlRun (mssql.sections).
--
-- Клавиши глобальные (группа <leader>d, см. plugins/which-key.lua):
--   <leader>do   — выполнить файл (в визуальном — выделенное) и записать ответ в файл
--                  (:SqlExport [путь]; без пути он спрашивается, предложен <имя>.txt
--                  рядом) и открыть его в текущем окне
--   <leader>dO   — то же, но подключение и база спрашиваются
-- :SqlSave — сохранить ответ из окна ответа. Выгрузка пачкой из пикера —
-- M.export_files (plugins/snacks.lua).

local sql = require("mssql.conn")
local target = require("mssql.target")
local sqlwin = require("mssql.win")
local sections = require("mssql.sections")

local M = {}

local notify = sql.notifier("SqlQuery")

---Куда выгружать по умолчанию: рядом с файлом, то же имя с .txt; у буфера без файла —
---в текущий каталог.
function M.export_path(bufname)
  if bufname ~= "" and not bufname:match("^%a[%w+.-]+://") then
    local stem = vim.fn.fnamemodify(bufname, ":r")
    local path = stem .. ".txt"
    -- у буфера .txt предложенным вышел бы он сам
    if path:lower() == bufname:lower() then
      return stem .. ".export.txt"
    end
    return path
  end
  return vim.fs.normalize(vim.uv.cwd()) .. "/export.txt"
end

---Флаги sqlcmd для выгрузки: таблица, как в окне ответа, но колонки режутся на 8000, а
---не на sections.column_width. CSV нет сознательно: sqlcmd не берёт значения в кавычки, а NULL
---в узкой колонке обрезает (NUL).
M.export_opts = { width = 65535, trunc = 8000 }

---Вывод sqlcmd для файла: без хвостовых пустых строк.
---@return string[]
function M.export_text(text)
  local lines = vim.split(text, "\n", { plain = true })
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    lines[#lines] = nil
  end
  return lines
end

---Текст скрипта к выгрузке: второй BOM остаётся в первой строке текстом (см. sql.strip_bom).
---В начале входа sqlcmd его съедает, а после вставленной строки он — «Incorrect syntax
---near '?'». SET NOCOUNT — без «(N rows affected)»: в таблице они только мешают.
local function export_lines(lines)
  lines = vim.list_extend({}, lines)
  lines[1] = lines[1] and sql.strip_bom(lines[1])
  return vim.list_extend({ "SET NOCOUNT ON;" }, lines)
end

---Создать папку и записать файл. Нет прав или путь занят файлом — это исключение,
---которое оборвало бы выгрузку пачкой посередине.
---@return string? err
local function write_file(path, lines)
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile(lines, path)
  end)
  if not ok then
    -- путь к lua-файлу перед кодом ошибки пользователю ни к чему
    return tostring(err):match("E%d+:[^\n]*") or tostring(err)
  end
end

---Выполнить части по очереди и записать ответы в path одним файлом: часть — секция со
---своим подключением или весь текст целиком. Одна часть — в файле только её ответ,
---несколько — каждый под строкой заголовка, как в окне :SqlRun. Ошибка sqlcmd в любой —
---дальше не идём и файл не трогаем, всё пришедшее — в окне: половина ответов в файле
---выглядела бы как полная выгрузка. Отмена обрывает цепочку: колбэк не зовётся.
---Не записался сам файл — ответ тоже в окне, чтобы не пропал.
---done(true, origin) — файл записан; origin — откуда выгрузку запустили (sqlwin.origin).
---@param parts { conn: table, db: string, lines: string[] }[]
local function export_to(parts, path, file, done)
  local origin = sqlwin.origin()
  local function output(answers)
    return #parts == 1 and answers[1].text or sections.join_answers(answers)
  end
  local function show_answer(answers, part)
    sqlwin.show({
      kind = "query",
      title = ("выгрузка @ %s/%s"):format(part.conn.name, part.db),
      text = output(answers),
      ctx = { file = file, conn = part.conn.name, db = part.db },
      filetype = "",
      bottom = true,
      origin = origin,
    })
  end
  sections.run_parts(parts, function(part)
    return {
      lines = export_lines(part.lines),
      opts = M.export_opts,
      progress = ("выгрузка с %s/%s… (<leader>dc — отменить)"):format(part.conn.name, part.db),
      title = "SqlExport",
    }
  end, function(code, part, answers)
    if code ~= 0 then
      notify(
        ("sqlcmd вернул %d (%s/%s), %s не записан"):format(
          code,
          part.conn.name,
          part.db,
          vim.fn.fnamemodify(path, ":t")
        ),
        vim.log.levels.ERROR
      )
      show_answer(answers, part)
      done(false)
      return false
    end
  end, function(answers)
    local last = parts[#parts]
    local err = write_file(path, M.export_text(output(answers)))
    if err then
      notify(("%s не записан: %s"):format(vim.fn.fnamemodify(path, ":t"), err), vim.log.levels.ERROR)
      show_answer(answers, last)
      return done(false)
    end
    notify(
      ("%s → %s"):format(#parts == 1 and (last.conn.name .. "/" .. last.db) or (#parts .. " секций"), path)
    )
    done(true, origin)
  end)
end

---Показать файл выгрузки: уже открытый — перечитать (иначе в буфере остаётся прошлый
---ответ), видимый — просто перейти в его окно, иначе — в текущем окне, без сплита:
---выгрузку открывают читать целиком (она широкая), а не сверять с запросом, и
---вертикальный сплит её только резал. К запросу возвращаются через <C-o> / bufferline.
---Ушедшего, пока шёл запрос (sqlwin.has_left), никуда не переносим: файл только
---появляется в списке буферов.
local function show_export(path, origin)
  local left = sqlwin.has_left(origin)
  local buf = sql.find_buf(path)
  if buf and vim.api.nvim_buf_is_loaded(buf) then
    -- checktime не замечает файл, переписанный в тот же момент с тем же размером, а
    -- :edit! перечитывает всегда. С несохранёнными правками — checktime: он спросит,
    -- а :edit! молча бы их выбросил
    if vim.bo[buf].modified then
      vim.cmd("checktime " .. buf)
    else
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent edit!")
      end)
    end
  end
  if left then
    vim.bo[buf or vim.fn.bufadd(path)].buflisted = true
    return
  end
  local win = buf and vim.fn.bufwinid(buf) or -1
  if win ~= -1 then
    return vim.api.nvim_set_current_win(win)
  end
  sqlwin.leave_answer()
  vim.cmd.edit(vim.fn.fnameescape(path))
end

---Строки файла как их видит nvim: открытый — из буфера (с несохранёнными правками),
---иначе загружаем буфером, а не readfile — так текст приходит уже перекодированным
---по fileencodings, а не сырыми байтами cp1251.
local function file_lines(path)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

---Путь выгрузки для файла: предлагается M.export_path, можно поправить. Относительный
---ввод отсчитывается от папки файла, а не от cwd: выгрузка «рядом» — основной сценарий,
---и относительный путь от cwd в пачке дал бы файлы в разных местах. Пустой ввод и Esc —
---файл пропускается, без выгрузки.
---@param src string
---@param cb fun(path: string|nil)
local function ask_path(default, base, cb)
  vim.ui.input({
    prompt = "Путь файла: ",
    default = default,
    completion = "file",
  }, function(input)
    input = input and vim.trim(input) or ""
    if input == "" then
      return cb(nil)
    end
    -- «~/…» тоже полный путь, его раскрывает normalize
    local absolute = input:match("^%a:[/\\]") or input:match("^[/\\]") or input:match("^~[/\\]")
    cb(vim.fs.normalize(absolute and input or vim.fs.joinpath(base, input)))
  end)
end

---:SqlExport [путь] — выполнить буфер (или диапазон) и записать ответ в файл, а не в
---окно, и открыть его рядом. Подключение и секции — как у :SqlRun. Без пути он
---спрашивается, как «Save As»: предложен <имя>.txt рядом, Esc — отмена. Подтверждения
---перезаписи нет сознательно: повторная выгрузка в тот же файл — обычный сценарий, а не
---случайность. Явный путь не спрашивается — команда остаётся пригодной для скриптов.
function M.export(opts)
  if sql.many_cursors("SqlExport") then
    return
  end
  if not sql.ensure("SqlExport") then
    return
  end
  local all, line1, line2, text = sections.command_range(opts)
  local lines = vim.list_slice(text, line1, line2)
  if vim.trim(table.concat(lines, "\n")) == "" then
    return notify("нечего выполнять", vim.log.levels.WARN)
  end
  local function run(path)
    local req = { all = all, line1 = line1, line2 = line2, text = text, bang = opts.bang }
    req.file, req.pick = sections.source_file(), sections.pick
    sections.resolve_parts(req, function(parts, file)
      export_to(parts, path, file, function(ok, origin)
        if ok then
          show_export(path, origin)
        end
      end)
    end)
  end
  local arg = vim.trim(opts.args or "")
  if arg ~= "" then
    return run(vim.fs.normalize(vim.fn.fnamemodify(arg, ":p")))
  end
  local default = M.export_path(vim.api.nvim_buf_get_name(0))
  ask_path(default, vim.fs.dirname(default), function(path)
    if path then
      run(path)
    end
  end)
end

---Сохранить ответ из текущего окна ответа в файл (<leader>dO там). Буфер nofile, так что
---:w в нём не работает. Путь предлагается как у выгрузки: <имя>.txt рядом с файлом-источником
---(у ответа без файла — export.txt в cwd), относительный ввод — от той же папки.
function M.save_answer()
  local buf = vim.api.nvim_get_current_buf()
  local src = (vim.b[buf].sqlctx or {}).file or ""
  local base = src ~= "" and vim.fs.dirname(vim.fs.normalize(src)) or vim.fs.normalize(vim.uv.cwd())
  ask_path(M.export_path(src), base, function(path)
    if not path then
      return
    end
    if
      vim.uv.fs_stat(path) and vim.fn.confirm("Перезаписать " .. path .. "?", "&Да\n&Нет", 2) ~= 1
    then
      return
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local err = write_file(path, M.export_text(table.concat(lines, "\n")))
    if err then
      return notify(("%s не записан: %s"):format(vim.fn.fnamemodify(path, ":t"), err), vim.log.levels.ERROR)
    end
    notify(("ответ → %s"):format(path))
  end)
end

---Выгрузить пачку файлов из пикера (<leader>do): каждый — в свой .txt рядом, как
---:SqlExport в самом файле, но без открытия ответов: из пикера выгружают пачкой, и
---десяток сплитов только мешал бы. Подключение — по правилам каждого файла, а с
---pick — одно, спрошенное раз на всю пачку. По очереди, а не разом: прогресс и
---<leader>dc рассчитаны на один sqlcmd.
---@param files string[]
---@param opts? { pick: boolean? }
function M.export_files(files, opts)
  opts = opts or {}
  if not sql.ensure("SqlExport") then
    return
  end
  local sqls, skipped = {}, {}
  for _, path in ipairs(files) do
    path = vim.fs.normalize(path)
    if vim.fn.isdirectory(path) == 0 and path:lower():match("%.sql$") then
      sqls[#sqls + 1] = path
    else
      skipped[#skipped + 1] = vim.fn.fnamemodify(path, ":t")
    end
  end
  if #skipped > 0 then
    notify("не .sql, пропущено: " .. table.concat(skipped, ", "), vim.log.levels.WARN)
  end
  if #sqls == 0 then
    return
  end

  -- chosen — подключение и база, спрошенные с opts.pick: одни на всю пачку
  local failed, chosen = {}, nil
  local function step(i)
    if i > #sqls then
      if #sqls > 1 then
        notify(
          #failed == 0 and ("выгружено файлов: %d"):format(#sqls)
            or ("не выгрузилось %d из %d: %s"):format(#failed, #sqls, table.concat(failed, ", ")),
          #failed == 0 and vim.log.levels.INFO or vim.log.levels.ERROR
        )
      end
      return
    end
    local src = sqls[i]
    local lines = file_lines(src)
    if vim.trim(table.concat(lines, "\n")) == "" then
      failed[#failed + 1] = vim.fn.fnamemodify(src, ":t")
      return step(i + 1)
    end
    ask_path(M.export_path(src), vim.fs.dirname(src), function(path)
      if not path then
        return step(i + 1)
      end
      local function fail()
        failed[#failed + 1] = vim.fn.fnamemodify(src, ":t")
        step(i + 1)
      end
      local function pick_target(bang, cb)
        if chosen then
          return cb(chosen.conn, chosen.db)
        end
        target.pick({
          file = src,
          bang = bang,
          prompt = "Выгрузка с:",
          title = "SqlExport",
          url_fallback = true,
        }, function(conn, dbs)
          if not bang then
            return cb(conn, dbs[1])
          end
          target.choose_db(conn, dbs, function(db)
            chosen = { conn = conn, db = db }
            cb(conn, db)
          end)
        end)
      end
      -- bang = opts.pick: выбранное руками, как у :SqlRun!, заголовков не слушает
      local req = { all = lines, line1 = 1, line2 = #lines, bang = opts.pick }
      req.file, req.pick, req.fail = src, pick_target, fail
      sections.resolve_parts(req, function(parts)
        export_to(parts, path, src, function(ok)
          if not ok then
            return fail()
          end
          step(i + 1)
        end)
      end)
    end)
  end
  step(1)
end

function M.setup()
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { desc = desc })
  end
  map(
    "n",
    "<leader>do",
    "<cmd>SqlExport<cr>",
    "Выполнить файл, ответ — в файл (спросит путь)"
  )
  map(
    "x",
    "<leader>do",
    sections.visual(M.export),
    "Выполнить выделенное, ответ — в файл (спросит путь)"
  )
  -- как <leader>dD/<leader>dT: заглавная — выбрать подключение и базу руками
  map(
    "n",
    "<leader>dO",
    "<cmd>SqlExport!<cr>",
    "Выгрузить ответ, выбрав подключение и базу"
  )
  map(
    "x",
    "<leader>dO",
    sections.visual(M.export, true),
    "Выгрузить выделенное, выбрав подключение и базу"
  )

  vim.api.nvim_create_user_command("SqlSave", M.save_answer, {
    desc = "Сохранить ответ из окна ответа в файл (путь спрашивается)",
  })
  vim.api.nvim_create_user_command("SqlExport", M.export, {
    bang = true,
    range = true,
    nargs = "?",
    complete = "file",
    desc = "Выполнить буфер или выделение, ответ записать в файл (по умолчанию рядом <имя>.txt; ! — выбрать подключение и базу)",
  })
end

return M
