-- Список проектов (<leader>fp, кнопка Projects на дашборде) Snacks собирает из
-- git-корней недавних файлов, а недавние файлы берутся из shada. Пока запись shada
-- была сломана (E138), список замер на старом снимке: c:/repo/dgsql в него попал,
-- а c:/repo/esql — нет. Чтобы список не зависел от истории, объявляем c:/repo
-- каталогом с проектами: fd сам найдёт в нём все репозитории по .git.

-- Сортировка файлов по времени изменения. fd/rg отдают файлы в порядке обхода
-- каталогов, и в items нет ничего, кроме пути, — поэтому mtime дописываем сами
-- в transform (он вызывается для каждого найденного файла).
local by_mtime = {
  transform = function(item)
    local stat = (vim.uv or vim.loop).fs_stat(Snacks.picker.util.path(item) or "")
    item.mtime = stat and stat.mtime.sec or 0
  end,
  -- score первым: пока запрос пуст, он одинаков у всех и порядок решает mtime;
  -- как только начали печатать — важнее качество совпадения, а mtime разводит
  -- файлы с равным score.
  sort = { fields = { "score:desc", "mtime:desc", "idx" } },
  -- без sort_empty матчер не сортирует вообще, пока строка поиска пуста
  matcher = { sort_empty = true },
}

-- Выкладка выделенного: отметить записи Tab и нажать <leader>dd — файлы уедут в базы
-- по тем же правилам, что и :SqlDeploy для открытого файла (mssql.deploy).
-- Маппинг буферный и такой же, как глобальный: без него <leader>dd в окне пикера
-- сработал бы глобальный и попробовал выложить сам буфер пикера, то есть ничего.
-- <leader>dD — то же, но подключение спрашивается (один раз на всю пачку).
-- <leader>do / <leader>dO — так же выполнить и выгрузить ответы рядом, как :SqlExport в
-- самом файле (mssql.export.export_files).
-- Модуль — по имени, require в момент нажатия: mssql грузится позже разбора этого спека.
local function sql_action(mod, fn, pick)
  return function(picker)
    -- fallback: без выделения выкладывается запись под курсором
    local files = vim.tbl_map(Snacks.picker.util.path, picker:selected({ fallback = true }))
    picker.list:set_selected() -- выделение съедено действием, как в explorer_del
    -- explorer живёт дальше (это сайдбар), разовый список — закрывается: иначе он
    -- закроет собой окно с ответом sqlcmd (и список подключений тоже)
    if picker.opts.source ~= "explorer" then
      picker:close()
    end
    require(mod)[fn](files, { pick = pick })
  end
end

local deploy_keys = {
  ["<leader>dd"] = { "sql_deploy", desc = "выложить .sql (SqlDeploy)" },
  ["<leader>dD"] = { "sql_deploy_pick", desc = "выложить .sql, выбрав подключение" },
  ["<leader>do"] = { "sql_export", desc = "выгрузить ответ .sql рядом (SqlExport)" },
  ["<leader>dO"] = {
    "sql_export_pick",
    desc = "выгрузить ответ .sql, выбрав подключение",
  },
}

local deploy = {
  actions = {
    sql_deploy = sql_action("mssql.deploy", "deploy_files", false),
    sql_deploy_pick = sql_action("mssql.deploy", "deploy_files", true),
    sql_export = sql_action("mssql.export", "export_files", false),
    sql_export_pick = sql_action("mssql.export", "export_files", true),
  },
  win = {
    list = { keys = deploy_keys },
    -- в строке поиска — только в нормальном режиме: в insert <leader> это обычный символ
    input = {
      keys = vim.tbl_map(function(k)
        return vim.tbl_extend("force", k, { mode = { "n" } })
      end, deploy_keys),
    },
  },
}

return {
  "folke/snacks.nvim",
  opts = {
    -- Дефолтный порог средней длины строки (1000) делает bigfile'ом любой однострочный
    -- json из пары десятков КБ (например, ответы sqlcmd с for json): filetype становится
    -- bigfile, jsonls не цепляется и форматировать нечем. 100 КБ на строку всё ещё
    -- отсекает действительно тяжёлые минифицированные файлы, а предел по размеру
    -- (1.5 МБ) остаётся дефолтным.
    bigfile = { line_length = 100 * 1000 },
    picker = {
      sources = {
        -- dev перекрывает дефолт целиком, поэтому дефолтные каталоги повторяем
        projects = {
          dev = { "~/dev", "~/projects", "c:/repo" },
          -- recent-проекты берутся из oldfiles, а туда попадает всё временное
          -- (*.dbout dadbod, тестовые файлы) — Temp в списке проектов не нужен.
          -- Сравнение по префиксу с учётом регистра, а часть путей в shada записана
          -- через короткое 8.3-имя профиля, поэтому оба варианта.
          filter = {
            paths = {
              ["~/AppData/Local/Temp"] = false,
              ["C:/Users/PESOTS~1/AppData/Local/Temp"] = false,
            },
          },
        },
        -- hidden/ignored включены сразу (то же, что h и i в пикере): нужны и dotfiles,
        -- и файлы вне репо / из .gitignore, а переключать вручную каждый раз лень
        files = vim.tbl_deep_extend(
          "force",
          { hidden = true, ignored = true },
          vim.deepcopy(by_mtime),
          vim.deepcopy(deploy)
        ),
        git_files = vim.tbl_deep_extend("force", vim.deepcopy(by_mtime), vim.deepcopy(deploy)),
        -- <leader>gs: выложить прямо из списка изменённых. Tab в строке поиска здесь
        -- занят git_stage, поэтому без выделения берётся файл под курсором.
        git_status = vim.deepcopy(deploy),
        -- дефолт explorer рисует превью в узкой (40 колонок) панели под деревом;
        -- preview = "main" вместо неё показывает файл в главном окне редактора
        explorer = vim.tbl_deep_extend(
          "force",
          { layout = { preview = "main" }, hidden = true, ignored = true },
          vim.deepcopy(deploy)
        ),
      },
    },
  },
}
