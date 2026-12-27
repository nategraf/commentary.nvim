local config = require("commentary.config")
local margin = require("commentary.margin")
local state = require("commentary.state")
local memory = require("commentary.storage.memory")

-- Other test files may leave floats and splits open.
local function single_window()
  vim.cmd("stopinsert")
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.cmd("only!")
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      single_window()
      vim.o.columns, vim.o.lines = 140, 40
    end,
    post_case = function()
      config.setup({})
      margin.refresh()
      vim.wait(30)
      single_window()
      vim.cmd("enew!")
      state._reset()
      vim.o.columns, vim.o.lines = 80, 24
    end,
  },
})

local function open(lines, notes, options)
  config.setup({ ui = { margin = vim.tbl_extend("force", { enabled = true }, options or {}) } })
  state._reset()
  memory._reset()
  state.init()
  margin.setup()
  local file = vim.fn.tempname() .. ".txt"
  vim.fn.writefile(lines, file)
  vim.cmd.edit(file)
  for _, note in ipairs(notes) do
    state.add_comment({
      file = require("commentary.utils").normalize_path(file),
      line_start = note[1],
      line_end = note[1],
      comment = note[2],
      author = "you",
      context_lines = { lines[note[1]] },
    })
  end
  vim.wait(60)
  return vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
end

local function margin_lines(source)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if win ~= source and vim.api.nvim_win_get_config(win).relative == "" then
      return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), win
    end
  end
end

local function virtual_lines(buf)
  local text = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines or {}) do
      table.insert(text, table.concat(vim.tbl_map(function(chunk) return chunk[1] end, line)))
    end
  end
  return text
end

T["comments sit level with their line, even below a wrapped one"] = function()
  local source = open({ string.rep("word ", 60), "second" }, { { 2, "About the second" } })
  local lines = margin_lines(source)
  local row = vim.fn.screenpos(source, 2, 1).row - vim.fn.getwininfo(source)[1].winrow + 1
  MiniTest.expect.equality(row > 2, true)
  MiniTest.expect.equality(lines[row], "  ┃ About the second")
end

T["comments on hidden lines sit with the visible text above them"] = function()
  if vim.fn.has("nvim-0.11") == 0 then
    MiniTest.skip("conceal_lines needs Neovim 0.11")
  end
  local source, buf = open({ "one", "block", "hidden", "four" }, { { 3, "About the block" } })
  local ns = vim.api.nvim_create_namespace("commentary_margin_test")
  vim.wo[source].conceallevel = 2
  vim.api.nvim_buf_set_extmark(buf, ns, 1, 0, { virt_lines = { { { "a" } }, { { "b" } } } })
  vim.api.nvim_buf_set_extmark(buf, ns, 2, 0, { conceal_lines = "" })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(margin_lines(source)[2], "  ┃ About the block")
end

T["the margin gives way in a narrow window and returns in a wide one"] = function()
  local source, buf = open({ "one", "two" }, { { 1, "A comment" } }, { narrow = "below" })
  MiniTest.expect.equality(margin_lines(source) ~= nil, true)
  vim.o.columns = 90
  vim.api.nvim_exec_autocmds("VimResized", {})
  vim.wait(60)
  MiniTest.expect.equality(margin_lines(source), nil)
  MiniTest.expect.equality(virtual_lines(buf)[1], "┃ A comment")
  vim.o.columns = 140
  vim.api.nvim_exec_autocmds("VimResized", {})
  vim.wait(60)
  MiniTest.expect.equality(margin_lines(source) ~= nil, true)
  MiniTest.expect.equality(#virtual_lines(buf), 0)
end

local function end_of_line_text(buf)
  local text = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    if mark[4].virt_text and mark[4].virt_text_pos == "eol" then
      text[mark[2] + 1] = mark[4].virt_text[1][1]
    end
  end
  return text
end

T["narrow windows show one fitted line and add none"] = function()
  vim.o.columns = 60
  local long = "This comment is longer than the space that is left"
  local source, buf = open({
    "short",
    string.rep("x", 40),
    string.rep("x", 58),
  }, { { 1, "Fits" }, { 2, long }, { 3, long } })
  local text = end_of_line_text(buf)
  MiniTest.expect.equality(margin_lines(source), nil)
  MiniTest.expect.equality(#virtual_lines(buf), 0)
  MiniTest.expect.equality(text[1]:match("Fits$"), "Fits")
  MiniTest.expect.equality(text[2]:match("…$"), "…")
  local used = vim.fn.getwininfo(source)[1].textoff + 40 + 1 + vim.fn.strdisplaywidth(text[2])
  MiniTest.expect.equality(used <= 60, true)
  MiniTest.expect.equality(text[3], nil)
end

T["end-of-line text is fitted again after scrolling and typing"] = function()
  vim.o.columns = 60
  local lines = {}
  for i = 1, 100 do
    lines[i] = "line " .. i
  end
  lines[90] = string.rep("x", 40)
  local source, buf = open(lines, { { 90, "This comment is longer than the space that is left" } })
  vim.api.nvim_win_set_cursor(source, { 90, 0 })
  vim.cmd("redraw")
  vim.api.nvim_exec_autocmds("WinScrolled", { pattern = tostring(source) })
  vim.wait(60)
  local before = end_of_line_text(buf)[90]
  MiniTest.expect.equality(before:match("…$"), "…")
  vim.api.nvim_buf_set_lines(buf, 89, 90, false, { string.rep("x", 30) })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
  vim.wait(60)
  local after = end_of_line_text(buf)[90]
  MiniTest.expect.equality(vim.fn.strdisplaywidth(after) > vim.fn.strdisplaywidth(before), true)
end

T["comments follow their line before the next sync"] = function()
  vim.o.columns = 60
  local source, buf = open({ "one", "two", "three" }, { { 2, "About two" } })
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new", "new" })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
  vim.wait(60)
  MiniTest.expect.equality(vim.tbl_keys(end_of_line_text(buf)), { 4 })
  local signs = vim.fn.sign_getplaced(buf, { group = "CommentarySigns" })[1].signs
  MiniTest.expect.equality(vim.tbl_map(function(sign) return sign.lnum end, signs), { 4 })
end

T["comments and signs on hidden lines show on the visible line"] = function()
  if vim.fn.has("nvim-0.11") == 0 then
    MiniTest.skip("conceal_lines needs Neovim 0.11")
  end
  vim.o.columns = 60
  local source, buf = open({ "one", "block", "hidden", "four" }, { { 3, "About it" } })
  vim.wo[source].conceallevel = 2
  local ns = vim.api.nvim_create_namespace("commentary_margin_test")
  vim.api.nvim_buf_set_extmark(buf, ns, 2, 0, { conceal_lines = "" })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(end_of_line_text(buf)[2]:match("About it$"), "About it")
  local signs = vim.fn.sign_getplaced(buf, { group = "CommentarySigns" })[1].signs
  MiniTest.expect.equality(vim.tbl_map(function(sign) return sign.lnum end, signs), { 2 })
end

T["crowded comments are shortened except the one under the cursor"] = function()
  local long = "This is a long comment that needs several lines in the margin to be shown completely"
  local source = open({ "one", "two", "three", "four", "five", "six" }, { { 1, long }, { 3, long } })
  vim.api.nvim_win_set_cursor(source, { 6, 0 })
  margin.refresh()
  vim.wait(60)
  local lines = margin_lines(source)
  MiniTest.expect.equality(lines[1]:match("…$") ~= nil, true)
  MiniTest.expect.equality(vim.startswith(lines[3], "  ┃ This is"), true)
  vim.api.nvim_win_set_cursor(source, { 1, 0 })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(table.concat(margin_lines(source), " "):gsub("  ┃", ""):gsub("%s+", " "):find(long, 1, true) ~= nil, true)
end

T["long threads are cut to the limit unless the cursor is on them"] = function()
  local text = {}
  for index = 1, 12 do
    text[index] = "Paragraph " .. index
  end
  local lines = {}
  for index = 1, 30 do
    lines[index] = "line " .. index
  end
  local source = open(lines, { { 2, table.concat(text, "\n") } }, { max_lines = 4 })
  vim.api.nvim_win_set_cursor(source, { 30, 0 })
  margin.refresh()
  vim.wait(60)
  local shown = margin_lines(source)
  MiniTest.expect.equality(shown[5], "  ┃ Paragraph 4 …")
  MiniTest.expect.equality(shown[6], "")
  vim.api.nvim_win_set_cursor(source, { 2, 0 })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(margin_lines(source)[13], "  ┃ Paragraph 12")
  config.get("ui.margin").max_lines = 0
  vim.api.nvim_win_set_cursor(source, { 30, 0 })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(margin_lines(source)[13], "  ┃ Paragraph 12")
end

T["the margin shares spare room with the text, and other windows keep theirs"] = function()
  vim.o.columns = 119
  local source = open({ "one" }, { { 1, "A comment" } })
  local _, side = margin_lines(source)
  local function widths()
    vim.api.nvim_exec_autocmds("VimResized", {})
    vim.wait(60)
    return { vim.api.nvim_win_get_width(source), vim.api.nvim_win_get_width(side) }
  end
  MiniTest.expect.equality(widths(), { 80, 38 })
  vim.o.columns = 139
  MiniTest.expect.equality(widths(), { 100, 38 })
  vim.o.columns = 159
  MiniTest.expect.equality(widths(), { 110, 48 })
  vim.o.columns = 219
  MiniTest.expect.equality(widths(), { 154, 64 })
  vim.o.columns = 159
  MiniTest.expect.equality(widths(), { 110, 48 })

  vim.o.columns = 219
  widths()
  vim.cmd("botright 40vnew")
  local other = vim.api.nvim_get_current_win()
  vim.wo[other].winfixwidth = true
  vim.api.nvim_set_current_win(source)
  for _, columns in ipairs({ 219, 190, 170, 219 }) do
    vim.o.columns = columns
    vim.wait(60)
    local got = widths()
    local shared = columns - 41 - 1
    MiniTest.expect.equality(vim.api.nvim_win_get_width(other), 40)
    MiniTest.expect.equality(got[1] + got[2], shared)
    MiniTest.expect.equality(got[2], math.min(34 + math.floor(math.max(0, shared + 1 - 139) / 2), 60) + 4)
  end
end

T["a width set by hand stays until the room changes"] = function()
  local source = open({ "one" }, { { 1, "A comment" } })
  local _, side = margin_lines(source)
  vim.wo[side].winfixwidth = false
  vim.api.nvim_win_set_width(source, 70)
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(vim.api.nvim_win_get_width(source), 70)
end

T["the margin closes with its window and with its last comment"] = function()
  local source = open({ "one" }, { { 1, "A comment" } })
  local _, win = margin_lines(source)
  state.clear()
  vim.wait(60)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
  vim.cmd("new")
  local other = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(source)
  state.add_comment({ file = require("commentary.utils").normalize_path(vim.api.nvim_buf_get_name(0)), line_start = 1, line_end = 1, comment = "Again" })
  vim.wait(60)
  MiniTest.expect.equality(#vim.api.nvim_tabpage_list_wins(0), 3)
  vim.cmd("quit")
  vim.wait(60)
  MiniTest.expect.equality(vim.api.nvim_tabpage_list_wins(0), { other })
end

T["disabled margins open nothing"] = function()
  local source, buf = open({ "one" }, { { 1, "A comment" } }, { enabled = false })
  MiniTest.expect.equality(margin_lines(source), nil)
  MiniTest.expect.equality(virtual_lines(buf), {})
end

T["a host that comes later takes the place of the margin"] = function()
  local win, buf = open({ "one", "two" }, { { 1, "Note" } })
  MiniTest.expect.equality(margin.mode(buf), "margin")
  local wins = #vim.api.nvim_tabpage_list_wins(0)
  margin.set_host(win, { window = function() return nil end })
  margin.refresh()
  vim.wait(60)
  MiniTest.expect.equality(#vim.api.nvim_tabpage_list_wins(0), wins - 1)
  MiniTest.expect.equality(margin.mode(buf), "eol")
  margin.set_host(win, nil)
end

return T
