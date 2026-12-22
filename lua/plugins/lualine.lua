-- Кодировка файла и BOM в строке статуса: в зеркалах T-SQL файлы обязаны быть utf-8 с BOM,
-- а старые встречаются в cp1251 (fileencodings = "ucs-bom,utf-8,cp1251") — видно сразу, а не после
-- деплоя с кракозябрами. LazyVim по умолчанию кодировку не показывает.
return {
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      table.insert(opts.sections.lualine_x, {
        function()
          -- fileencoding пуст у нового буфера, пока его не записали: тогда он пишется в encoding
          local enc = vim.bo.fileencoding ~= "" and vim.bo.fileencoding or vim.o.encoding
          return enc:upper() .. (vim.bo.bomb and " BOM" or "")
        end,
        -- только у файлов: у терминала, дерева и окон ответов sqlcmd кодировка ни о чём не говорит
        cond = function()
          return vim.bo.buftype == ""
        end,
      })
    end,
  },
}
