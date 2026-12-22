-- Сниппет, имя которого набрано целиком, хотят развернуть, а по счёту blink он не всегда
-- первый: со сниппетов тот снимает 4 очка, а словам, которые недавно принимали, добавляет
-- до 6 и ещё 2 тем, что есть рядом в буфере. Набрано use: сниппет use — 64, столбец
-- userID — 60, но принятый один раз и видимый рядом — уже 66. Поэтому сниппеты с точным
-- совпадением (item.exact: набранное слово == label) ставим перед всеми отдельной
-- сортировкой, до счёта.
local function exact_snippet_first(a, b)
  local ea = a.exact and a.source_id == "snippets"
  local eb = b.exact and b.source_id == "snippets"
  if ea ~= eb then
    return ea
  end
end

return {
  "saghen/blink.cmp",
  optional = true,
  opts = function(_, opts)
    opts.fuzzy = opts.fuzzy or {}
    opts.fuzzy.sorts = vim.list_extend({ exact_snippet_first }, opts.fuzzy.sorts or { "score", "sort_text" })
  end,
}
