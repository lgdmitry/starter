-- Окна с ответом (mssql.win): два места на всё, следующий ответ — в готовое окно.

local t = require("helpers")
local describe, it, eq = t.describe, t.it, t.eq

local function reset()
  vim.cmd("silent! only")
  vim.cmd("enew!")
  t.fresh()
  return require("mssql.win"), vim.api.nvim_get_current_win()
end

local function sqlwins()
  local out = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.b[vim.api.nvim_win_get_buf(win)].sqlwin then
      out[#out + 1] = win
    end
  end
  return out
end

local function buffer_map(buf, lhs)
  local m = vim.api.nvim_buf_call(buf, function()
    return vim.fn.maparg(lhs, "n", false, true)
  end)
  return m.buffer == 1 and m or nil
end

describe("show", function()
  it("нижнее окно переиспользуется", function()
    local sqlwin = reset()
    sqlwin.show({ kind = "query", title = "a", text = "1", bottom = true })
    sqlwin.show({ kind = "deploy", title = "b", text = "2", bottom = true })
    eq(1, #sqlwins())
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    eq({ "2" }, t.lines(0))
    eq("deploy", vim.b.sqlwin.kind)
  end)
  it("код объекта — в своём, вертикальном окне", function()
    local sqlwin = reset()
    sqlwin.show({ kind = "query", title = "a", text = "1", bottom = true })
    sqlwin.show({ kind = "object", title = "b", text = "2" })
    eq(2, #sqlwins())
    eq("side", vim.b.sqlwin.slot)
    eq("sql", vim.bo.filetype)
  end)
  it(
    "использования — в своём окне рядом с нижним, результат не затирают",
    function()
      local sqlwin = reset()
      sqlwin.show({ kind = "query", title = "a", text = string.rep("x\n", 15), bottom = true })
      local result = vim.api.nvim_get_current_win()
      sqlwin.show({ kind = "usages", title = "b", text = "2", bottom = true })
      eq(2, #sqlwins())
      eq("aside", vim.b.sqlwin.slot)
      eq(result, vim.b.sqlwin.from, "q вернёт в результат")
      eq(16, vim.api.nvim_win_get_height(result), "высоту результата не сплющило")
      eq(vim.api.nvim_win_get_position(result)[1], vim.api.nvim_win_get_position(0)[1], "рядом, а не под")
      eq("x", t.lines(vim.api.nvim_win_get_buf(result))[1])
      sqlwin.show({ kind = "usages", title = "c", text = "3", bottom = true })
      eq(2, #sqlwins(), "повторный — в то же окно")
      eq({ "3" }, t.lines(0))
    end
  )
  it(
    "enum из результата — рядом, результат на месте; новый результат — слева от справки",
    function()
      local sqlwin = reset()
      sqlwin.show({ kind = "query", title = "a", text = "1", bottom = true })
      local result = vim.api.nvim_get_current_win()
      sqlwin.show({ kind = "enum", title = "e", text = "2", bottom = true })
      eq(2, #sqlwins())
      eq({ "1" }, t.lines(vim.api.nvim_win_get_buf(result)), "результат не затёрт")
      local aside = vim.api.nvim_get_current_win()
      vim.cmd("close")
      vim.api.nvim_set_current_win(result)
      vim.cmd("close")
      sqlwin.show({ kind = "message", title = "m", text = "3", bottom = true })
      aside = vim.api.nvim_get_current_win()
      vim.cmd("wincmd p")
      sqlwin.show({ kind = "query", title = "q", text = "4", bottom = true })
      eq(vim.api.nvim_win_get_position(aside)[1], vim.api.nvim_win_get_position(0)[1], "в одну полосу")
      t.truthy(vim.api.nvim_win_get_position(0)[2] < vim.api.nvim_win_get_position(aside)[2], "слева")
    end
  )
  it("прошлый ответ не стирается: <C-o> возвращает к нему", function()
    local sqlwin = reset()
    sqlwin.show({ kind = "object", title = "x", text = "code x" })
    local first = vim.api.nvim_get_current_buf()
    sqlwin.show({ kind = "object", title = "y", text = "code y" })
    eq(2, #vim.api.nvim_tabpage_list_wins(0), "то же окно")
    eq(true, vim.api.nvim_buf_is_valid(first), "x жив")
    vim.cmd.normal({ args = { vim.keycode("<C-o>") }, bang = true })
    eq(first, vim.api.nvim_get_current_buf())
    eq({ "code x" }, t.lines(0))
  end)
  it("тот же ответ ещё раз — вытесняет прежний, а не копится", function()
    local sqlwin = reset()
    sqlwin.show({ kind = "object", title = "x", text = "1" })
    local first = vim.api.nvim_get_current_buf()
    sqlwin.show({ kind = "object", title = "y", text = "2" })
    sqlwin.show({ kind = "object", title = "x", text = "3" })
    eq(false, vim.api.nvim_buf_is_valid(first))
    t.truthy(vim.api.nvim_buf_get_name(0):find("sql://x$"), vim.api.nvim_buf_get_name(0))
  end)
  it("хранится не больше keep ответов", function()
    local sqlwin = reset()
    sqlwin.keep = 2
    local bufs = {}
    for i = 1, 4 do
      sqlwin.show({ kind = "object", title = "o" .. i, text = tostring(i) })
      bufs[i] = vim.api.nvim_get_current_buf()
    end
    eq({ false, false, true, true }, vim.tbl_map(vim.api.nvim_buf_is_valid, bufs))
  end)
  it("буфер: имя, пустой хвост срезан, только чтение, ctx", function()
    local sqlwin = reset()
    local ctx = { file = "f.sql", conn = "c", db = "d" }
    sqlwin.show({ title = "x @ c/d", text = "a\nb\n\n  \n", ctx = ctx, filetype = "" })
    eq({ "a", "b" }, t.lines(0))
    t.truthy(vim.api.nvim_buf_get_name(0):find("sql://x @ c/d", 1, true), "имя буфера")
    eq(false, vim.bo.modifiable)
    eq("nofile", vim.bo.buftype)
    eq(ctx, vim.b.sqlctx)
  end)
  it("высота нижнего окна — по строкам, от 5 до 20", function()
    local sqlwin = reset()
    sqlwin.show({ title = "a", text = "1", bottom = true })
    eq(5, vim.api.nvim_win_get_height(0))
    sqlwin.show({ title = "b", text = string.rep("x\n", 40), bottom = true })
    eq(20, vim.api.nvim_win_get_height(0))
  end)
  it("focus=false — курсор остаётся где был", function()
    local sqlwin, main = reset()
    sqlwin.show({ title = "a", text = "1", bottom = true, focus = false })
    eq(main, vim.api.nvim_get_current_win())
  end)
  it("ответ из окна ответа наследует, куда возвращаться", function()
    local sqlwin, main = reset()
    sqlwin.show({ title = "a", text = "1", bottom = true })
    sqlwin.show({ title = "b", text = "2", bottom = true })
    eq(main, vim.b.sqlwin.from)
  end)
end)

describe("клавиши", function()
  it("K, gK, gf и q — буферные", function()
    local sqlwin = reset()
    sqlwin.show({ title = "a", text = "1", bottom = true, filetype = "" })
    for _, lhs in ipairs({ "K", "gK", "gf", "q" }) do
      t.truthy(buffer_map(0, lhs), lhs)
    end
  end)
  it(
    "окно не тянет за собой mssql.object — зависимость только в одну сторону",
    function()
      local sqlwin = reset()
      sqlwin.show({ title = "a", text = "1", bottom = true })
      eq(nil, package.loaded["mssql.object"])
    end
  )
  it("q закрывает и возвращает в исходное окно", function()
    local sqlwin, main = reset()
    vim.cmd("vsplit")
    local other = vim.api.nvim_get_current_win()
    sqlwin.show({ title = "a", text = "1", bottom = true })
    buffer_map(0, "q").callback()
    eq(other, vim.api.nvim_get_current_win())
    eq(0, #sqlwins())
    t.truthy(main ~= other)
  end)
end)

describe("q в единственном окне", function()
  local function fresh_buffers()
    local sqlwin = reset()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if buf ~= vim.api.nvim_get_current_buf() then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    return sqlwin
  end

  it("показывает самый недавний листуемый буфер", function()
    local sqlwin = fresh_buffers()
    vim.cmd("enew!")
    local older = vim.api.nvim_get_current_buf()
    vim.bo.buflisted = true
    local recent = vim.api.nvim_create_buf(true, false)
    -- lastused — в секундах: без паузы оба были бы «одновременно»
    vim.uv.sleep(1100)
    vim.api.nvim_set_current_buf(recent)
    sqlwin.show({ title = "a", text = "1" })
    vim.cmd("only")
    buffer_map(0, "q").callback()
    eq(recent, vim.api.nvim_get_current_buf())
    t.truthy(older ~= recent)
  end)
  it("листуемых нет — пустой буфер", function()
    local sqlwin = fresh_buffers()
    sqlwin.show({ title = "a", text = "1" })
    local answer = vim.api.nvim_get_current_buf()
    vim.cmd("only")
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      vim.bo[buf].buflisted = false
    end
    buffer_map(0, "q").callback()
    t.truthy(vim.api.nvim_get_current_buf() ~= answer)
    eq({ "" }, t.lines(0))
    eq(nil, vim.b.sqlwin)
  end)
end)

describe("ответ не отбирает фокус", function()
  ---nvim_get_mode на время fn отвечает mode.
  local function in_mode(mode, blocking, fn)
    local get_mode = vim.api.nvim_get_mode
    vim.api.nvim_get_mode = function()
      return { mode = mode, blocking = blocking }
    end
    local ok, err = pcall(fn)
    vim.api.nvim_get_mode = get_mode
    assert(ok, err)
  end

  local function show(sqlwin, origin, o)
    sqlwin.show(
      vim.tbl_extend("force", { kind = "query", title = "a", text = "1", bottom = true, origin = origin }, o or {})
    )
  end

  ---Окно ответа во вкладке tab (окно одно).
  local function answer(tab)
    local found = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab or 0)) do
      if vim.b[vim.api.nvim_win_get_buf(win)].sqlwin then
        found[#found + 1] = win
      end
    end
    eq(1, #found, "окон ответа")
    return found[1], vim.api.nvim_win_get_buf(found[1])
  end

  it("не ушёл — курсор в ответе, как раньше", function()
    local sqlwin = reset()
    local origin = sqlwin.origin()
    show(sqlwin, origin)
    eq(answer(), vim.api.nvim_get_current_win())
  end)
  it(
    "ушёл в другое окно — ответ снизу во всю ширину, фокус на месте",
    function()
      local sqlwin, main = reset()
      local origin = sqlwin.origin()
      vim.cmd("vsplit")
      local other = vim.api.nvim_get_current_win()
      local entered = 0
      local au = vim.api.nvim_create_autocmd("WinEnter", {
        callback = function()
          entered = entered + 1
        end,
      })
      show(sqlwin, origin, { text = string.rep("x\n", 7), filetype = "" })
      vim.api.nvim_del_autocmd(au)
      eq(other, vim.api.nvim_get_current_win())
      eq(0, entered, "WinEnter")
      local win, buf = answer()
      eq(8, vim.api.nvim_win_get_height(win))
      eq(main, vim.b[buf].sqlwin.from)
      eq(vim.o.columns, vim.api.nvim_win_get_width(win), "снизу во всю ширину")
      -- окно ответа уже есть — обновляется оно
      show(sqlwin, origin, { title = "b", text = "2" })
      eq(win, (answer()))
      eq({ "2" }, t.lines(vim.api.nvim_win_get_buf(win)))
      eq(other, vim.api.nvim_get_current_win())
    end
  )
  it(
    "ушёл в другую вкладку — ответ в исходной, вкладка не меняется",
    function()
      local sqlwin = reset()
      vim.cmd("silent! tabonly")
      local origin = sqlwin.origin()
      local home = vim.api.nvim_get_current_tabpage()
      vim.cmd("tabnew")
      local tab = vim.api.nvim_get_current_tabpage()
      show(sqlwin, origin)
      eq(tab, vim.api.nvim_get_current_tabpage())
      eq(1, #vim.api.nvim_tabpage_list_wins(tab))
      answer(home)
      vim.cmd("tabonly")
    end
  )
  it(
    "исходное окно закрыли — рядом с обычным окном текущей вкладки",
    function()
      local sqlwin = reset()
      vim.cmd("vsplit")
      local origin = sqlwin.origin()
      vim.cmd("close")
      local left = vim.api.nvim_get_current_win()
      local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
        relative = "editor",
        row = 1,
        col = 1,
        width = 10,
        height = 3,
      })
      show(sqlwin, origin)
      eq(float, vim.api.nvim_get_current_win())
      local _, buf = answer()
      eq(left, vim.b[buf].sqlwin.from)
      vim.api.nvim_win_close(float, true)
    end
  )
  it("режим не normal или ввод заблокирован — тоже ушёл", function()
    for _, case in ipairs({ { "i", false }, { "v", false }, { "c", false }, { "n", true } }) do
      local sqlwin, main = reset()
      local origin = sqlwin.origin()
      in_mode(case[1], case[2], function()
        show(sqlwin, origin)
      end)
      eq(main, vim.api.nvim_get_current_win(), case[1])
    end
  end)
  it(
    "запуск из insert без правок — ответ забирает фокус, с правками — нет",
    function()
      local sqlwin, main = reset()
      local origin
      in_mode("i", false, function()
        origin = sqlwin.origin()
        show(sqlwin, origin)
      end)
      eq(answer(), vim.api.nvim_get_current_win())
      vim.api.nvim_set_current_win(main)
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "typed" })
      in_mode("i", false, function()
        show(sqlwin, origin)
      end)
      eq(main, vim.api.nvim_get_current_win())
    end
  )
end)
