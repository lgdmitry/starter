-- HTTP-клиент для .http-файлов. Не kulala: с 6.x тот отправляет запросы через
-- собственный kulala-core, а с 7.x этот бинарник закрыт и требует лицензионный
-- токен. rest.nvim вызывает обычный curl CLI.
return {
  {
    "rest-nvim/rest.nvim",
    ft = "http",
    cmd = "Rest",
    init = function()
      vim.g.rest_nvim = {
        -- Внутренние сервисы ходят по https с самоподписанными сертификатами,
        -- а флага на отдельный запрос у rest.nvim нет — только глобальный -k.
        request = { skip_ssl_verification = true },
        -- --compressed добавляется, только если в запросе есть Accept-Encoding: gzip
        clients = { curl = { opts = { set_compressed = true } } },
      }
    end,
    dependencies = {
      "nvim-treesitter/nvim-treesitter",
      opts = function(_, opts)
        opts.ensure_installed = opts.ensure_installed or {}
        table.insert(opts.ensure_installed, "http")
      end,
    },
    keys = {
      { "<leader>R", "", desc = "+Rest", ft = "http" },
      { "<leader>Rs", "<cmd>Rest run<cr>", desc = "Send the request", ft = "http" },
      { "<leader>Rr", "<cmd>Rest last<cr>", desc = "Replay the last request", ft = "http" },
      { "<leader>Ro", "<cmd>Rest open<cr>", desc = "Open result pane", ft = "http" },
      { "<leader>Re", "<cmd>Rest env select<cr>", desc = "Select env file", ft = "http" },
    },
  },
}
