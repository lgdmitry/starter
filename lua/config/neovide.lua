-- Настройки GUI-клиента Neovide. В терминале (Alacritty) модуль ничего не делает:
-- vim.g.neovide Neovide выставляет сам, до загрузки init.lua.
local M = {}

---Шаг зума: множитель, а не прибавка, чтобы каждое нажатие меняло размер заметно
---одинаково и на мелком, и на крупном шрифте.
local ZOOM_STEP = 1.1

local function zoom(factor)
  vim.g.neovide_scale_factor = factor and vim.g.neovide_scale_factor * factor or 1.0
end

function M.setup()
  if not vim.g.neovide then
    return
  end

  -- Шрифт тот же, что в alacritty.toml, чтобы переход между ними не бил по глазам;
  -- кегль меньше (там 15).
  vim.o.guifont = "JetBrainsMono NF:h14"

  -- Neovide ставит 'background' по теме Windows, а она светлая — и herdr уходит в
  -- light. В Alacritty фон тёмный, потому что nvim спрашивает цвет фона у самого
  -- терминала (OSC 11), а не у системы. vim.g.neovide_theme в 0.16 уже нет: Neovide
  -- просто не трогает 'background', если его выставил кто-то другой (can_set_background).
  vim.o.background = "dark"

  -- Никаких анимаций: любая из них — это кадры, в которые на экране ещё не то, что уже
  -- в буфере, то есть ощущаемая задержка ввода. Та же причина, что у snacks_animate
  -- в options.lua. Нули, а не мелкие значения: при нуле Neovide рисует сразу итог.
  vim.g.neovide_cursor_animation_length = 0
  vim.g.neovide_cursor_trail_size = 0
  vim.g.neovide_cursor_animate_in_insert_mode = false
  vim.g.neovide_cursor_animate_command_line = false
  vim.g.neovide_cursor_vfx_mode = ""
  vim.g.neovide_scroll_animation_length = 0
  vim.g.neovide_scroll_animation_far_lines = 0
  vim.g.neovide_position_animation_length = 0

  -- Размытие и тени под плавающими окнами — лишние проходы GPU на каждый кадр с
  -- float (пикеры snacks, which-key, hover) и ничего не дают, кроме вида.
  vim.g.neovide_floating_blur_amount_x = 0
  vim.g.neovide_floating_blur_amount_y = 0
  vim.g.neovide_floating_shadow = false

  vim.g.neovide_hide_mouse_when_typing = true

  -- Окна Neovide для dgsql и esql в Alt+Tab и на панели задач иначе оба называются
  -- «Neovide». Ярлык задаёт только рабочую папку, по ней и различаем — как title в
  -- профилях Alacritty.
  vim.o.title = true
  vim.o.titlestring = "Neovim · %{fnamemodify(getcwd(), ':t')}"

  vim.keymap.set("n", "<C-=>", function()
    zoom(ZOOM_STEP)
  end, { desc = "Zoom in (Neovide)" })
  vim.keymap.set("n", "<C-->", function()
    zoom(1 / ZOOM_STEP)
  end, { desc = "Zoom out (Neovide)" })
  vim.keymap.set("n", "<C-0>", function()
    zoom()
  end, { desc = "Reset zoom (Neovide)" })

  vim.keymap.set("n", "<F11>", function()
    vim.g.neovide_fullscreen = not vim.g.neovide_fullscreen
  end, { desc = "Toggle fullscreen (Neovide)" })

  -- В Alacritty Ctrl+Shift+V вставляет сам терминал. У GUI терминала нет, и без этого
  -- вставить из системного буфера в insert, командную строку и :terminal было бы нечем.
  -- В normal вставка и так идёт из системного буфера: LazyVim ставит clipboard=unnamedplus.
  -- Shift+Insert — по той же причине: в Alacritty его тоже обрабатывал терминал.
  for _, key in ipairs({ "<C-S-v>", "<S-Insert>" }) do
    vim.keymap.set({ "i", "c" }, key, "<C-r>+", { desc = "Paste from clipboard (Neovide)" })
    vim.keymap.set("t", key, function()
      vim.api.nvim_paste(vim.fn.getreg("+"), true, -1)
    end, { desc = "Paste from clipboard (Neovide)" })
  end
  -- В normal вставляем перед курсором, как Shift+Insert в терминале: текст встаёт туда,
  -- где стоит курсор, а не после него.
  vim.keymap.set("n", "<S-Insert>", '"+P', { desc = "Paste from clipboard (Neovide)" })
end

return M
