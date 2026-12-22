-- Открывать при старте последнюю сессию вместо дашборда (логика — в config.session).
return {
  "folke/persistence.nvim",
  -- init выполняется на старте, до VimEnter. В lua/config/autocmds.lua это положить
  -- нельзя: LazyVim грузит его на VeryLazy, то есть уже после VimEnter.
  init = function()
    require("config.session").setup()
  end,
  config = function(_, opts)
    local persistence = require("persistence")
    local git_branch = persistence.branch
    -- подменяем в самом модуле: имя файла при сохранении и загрузке должно совпадать
    persistence.branch = function()
      return require("config.session").branch(git_branch)
    end
    persistence.setup(opts)
  end,
}
