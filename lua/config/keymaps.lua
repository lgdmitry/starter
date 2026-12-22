-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

-- Своя группа, а не <leader>c: там у LazyVim code, и <leader>cf — это Format.
-- Относительно корня проекта, а не cwd: `%:.` для файла вне cwd молча отдаёт полный
-- путь, а cwd тут часто не проект (nvim открыт из домашней папки). normalize нужен
-- и для сравнения: имя буфера бывает с `c:` и смешанными слешами, а корень — с `C:\`.
vim.keymap.set("n", "<leader>yp", function()
  local file = vim.fs.normalize(vim.fn.expand("%:p"))
  local rel = vim.fs.relpath(vim.fs.normalize(LazyVim.root()), file)
  vim.fn.setreg("+", ((rel or file):gsub("/", "\\")))
end, { desc = "Yank path from project root" })
vim.keymap.set("n", "<leader>yP", function()
  vim.fn.setreg("+", (vim.fs.normalize(vim.fn.expand("%:p")):gsub("/", "\\")))
end, { desc = "Yank full path" })
vim.keymap.set("n", "<leader>yf", function()
  vim.fn.setreg("+", vim.fn.expand("%:t"))
end, { desc = "Yank filename" })

-- Snacks.bufdelete.all() окна не трогает: сплиты остаются, просто с пустым буфером
-- в каждом. Схлопываем их до одного, чтобы вышел чистый лист. Вкладки тоже: :only
-- их не трогает, и пустой буфер в окнах других вкладок переживает открытие файла —
-- пикер удаляет пустой буфер, только если тот больше нигде не показан.
-- wipe, а не delete: после :bdelete буфер файла остаётся (unlisted), и :edit того же
-- файла берёт его, а не переиспользует пустой — пустой висит фантомным [No Name].
vim.keymap.set("n", "<leader>ba", function()
  Snacks.bufdelete.all({ wipe = true })
  vim.cmd("silent! tabonly | silent! only")
end, { desc = "Delete All Buffers and Windows" })

-- Диалог с полным путём текущего файла: правишь имя или папку прямо в нём, как в
-- «Save As» других редакторов (completion = "file" даёт <Tab> по путям в Snacks.input).
-- Папку создаём сами: :saveas в несуществующую падает с E212. Существующий файл
-- :saveas без ! не перезапишет (E13), поэтому сначала спрашиваем.
-- Новый буфер — это обычно вывод запроса (результат из sqlcmd), который кладут рядом
-- со скриптом: поэтому по умолчанию берём путь последнего открытого .sql-буфера с
-- расширением .txt. По lastused, а не по alternate: из окна результата # часто
-- указывает не на скрипт, а соседний сплит со скриптом всегда был активен недавно.
local function sql_sibling_txt()
  local bufs = vim.fn.getbufinfo({ buflisted = 1 })
  table.sort(bufs, function(a, b)
    return a.lastused > b.lastused
  end)
  for _, b in ipairs(bufs) do
    if b.bufnr ~= vim.api.nvim_get_current_buf() and b.name:lower():match("%.sql$") then
      return vim.fn.fnamemodify(b.name, ":p:r") .. ".txt"
    end
  end
end

vim.keymap.set("n", "<leader>fS", function()
  local cur = vim.fn.expand("%:p")
  local default = cur ~= "" and cur or sql_sibling_txt() or vim.fn.getcwd() .. "/"
  vim.ui.input({ prompt = "Save As: ", default = default, completion = "file" }, function(path)
    if not path or vim.trim(path) == "" then
      return
    end
    path = vim.fn.fnamemodify(vim.fn.expand(vim.trim(path)), ":p")
    if vim.fn.isdirectory(path) == 1 then
      return vim.notify("Path is a directory: " .. path, vim.log.levels.WARN)
    end
    local bang = ""
    if vim.uv.fs_stat(path) then
      if vim.fn.confirm("Overwrite " .. path .. "?", "&Yes\n&No", 2) ~= 1 then
        return
      end
      bang = "!"
    end
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local ok, err = pcall(vim.cmd, "saveas" .. bang .. " " .. vim.fn.fnameescape(path))
    if not ok then
      vim.notify(err, vim.log.levels.ERROR)
    end
  end)
end, { desc = "Save As" })

-- vim.ui.open ошибку не показывает, а возвращает вторым значением — без проверки
-- неудачный запуск (нет ассоциации, буфер без файла) проходил бы молча.
vim.keymap.set("n", "<leader>fO", function()
  local file = vim.fn.expand("%:p")
  if file == "" then
    return vim.notify("Buffer has no file", vim.log.levels.WARN)
  end
  local _, err = vim.ui.open(file)
  if err then
    vim.notify(err, vim.log.levels.ERROR)
  end
end, { desc = "Open with System Application" })

vim.keymap.set("i", "hh", "<Esc>l", { desc = "Exit insert mode" })
