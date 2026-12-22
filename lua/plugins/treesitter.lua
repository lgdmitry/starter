return {
  "nvim-treesitter/nvim-treesitter",
  -- Для sql treesitter выключен: грамматика не про T-SQL (на процедурах dgsql в узлы
  -- ERROR попадает от трети до почти всех строк), а подготовка её запросов стоила
  -- ~130 мс на первом .sql, то есть на каждом старте с сессией. Подсвечивает
  -- синтаксис Vim (диалект — sql_type_default в config/options.lua), отступы ставит
  -- sqlkit, свёртки — по отступам, как у всех файлов без treesitter.
  -- Через несуществующий язык, а не opts.*.disable: те знает только LazyVim, а дерево
  -- строит ещё и snacks (границы блока у линий отступа). Блоки ```sql в markdown это
  -- не задевает: там парсер ищут по имени языка, а не по типу файла.
  init = function()
    vim.treesitter.language.register("sql_disabled", "sql")
  end,
  -- regex просит Snacks picker (подсветка поисковых запросов) — без него
  -- :checkhealth snacks пишет "Missing Treesitter languages: regex".
  opts = { ensure_installed = { "regex" } },
}
