-- Diff по всему репозиторию в два окна: список изменённых файлов слева, по выбору — side-by-side.
-- gitsigns (<leader>ghd) умеет только текущий файл, а для ревью коммита или ветки нужен весь набор.
return {
  {
    "sindrets/diffview.nvim",
    cmd = { "DiffviewOpen", "DiffviewFileHistory", "DiffviewClose" },
    keys = {
      {
        "<leader>gv",
        function()
          -- одна клавиша и открывает, и закрывает: diffview живёт в отдельной вкладке,
          -- и без toggle закрывать её приходится командой
          if require("diffview.lib").get_current_view() then
            vim.cmd("DiffviewClose")
          else
            vim.cmd("DiffviewOpen")
          end
        end,
        desc = "Diffview (toggle)",
      },
      { "<leader>gV", "<cmd>DiffviewFileHistory %<cr>", desc = "Diffview File History" },
    },
    opts = {},
  },
}
