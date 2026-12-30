-- Topics, the Overview and the pages that both are shown on, without a forge.
local commentary = require("commentary")
local refresh = require("commentary.refresh")
local state = require("commentary.state")
local ui = require("commentary.ui")
local utils = require("commentary.utils")
local eq, match = MiniTest.expect.equality, MiniTest.expect.match
local original = { cwd = vim.fn.getcwd(), notify = vim.notify, input = ui.show_comment_input, confirm = ui.confirm }
local project, messages
local me = vim.fn.expand("$USER")

local function wait(predicate)
  assert(vim.wait(10000, predicate, 10), "timed out")
end

local function sync()
  local done = false
  state.request_sync(function() done = true end)
  wait(function() return done and not refresh.is_running() end)
end

local function text()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
end

local function key(action)
  press((require("commentary.config").get("keymaps." .. action).key:gsub("<leader>", vim.g.mapleader or "\\")))
end

--- What the user writes in the input window.
local function write(answer)
  ui.show_comment_input = function(callback) callback(answer) end
end

local function files()
  return vim.fn.glob(project .. "/.commentary/*.md", false, true)
end

--- Another program adds a comment to a thread.
local function agent_says(path, comment, time)
  local lines = vim.fn.readfile(path)
  vim.list_extend(lines, { "", "---", "", "### Claude - " .. (time or os.date("%Y-%m-%d %H:%M:%S", os.time() + 5)), "" })
  vim.fn.writefile(vim.list_extend(lines, vim.split(comment, "\n")), path)
  sync()
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    vim.o.swapfile = false
    messages = {}
    vim.notify = function(message) table.insert(messages, message) end
    project = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/topics"
    vim.fn.mkdir(project .. "/.git", "p")
    vim.fn.writefile({ "one", "two", "three" }, project .. "/file.txt")
    vim.fn.chdir(project)
    state._reset()
    commentary.setup({ comment = { storage = { backend = "file" } } })
    vim.cmd("edit file.txt")
    sync()
  end,
  post_case = function()
    wait(function() return not refresh.is_running() end)
    vim.notify, ui.show_comment_input = original.notify, original.input
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    state._reset()
    vim.fn.chdir(original.cwd)
    vim.fn.delete(project, "rf")
  end,
} })

T["a topic is started without leaving the code"] = function()
  write("How do we test this?\n\nI see two ways.")
  commentary.new_topic()
  eq(vim.api.nvim_buf_get_name(0), project .. "/file.txt")
  eq(vim.fn.sign_getplaced(0, { group = "CommentarySigns" })[1].signs, {})
  local stored = table.concat(vim.fn.readfile(files()[1]), "\n")
  match(stored, "^%-%-%-\nscope: topic\ntime: [^\n]+\nauthor: [^\n]+\nthread_id: [^\n]+\n%-%-%-\n\n## Comments\n")
  local comment = state.get_comments()[1]
  eq({ comment.scope, comment.title, comment.line_start }, { "topic", "How do we test this?", nil })
end

T["titles are the first line of the text"] = function()
  eq({ utils.topic_title("## A plan\n\n- one") }, { "A plan", "- one" })
  eq({ utils.topic_title("Short") }, { "Short", "" })
  eq({ utils.topic_title(" ") }, { "Topic", "" })
end

T["an empty Overview says what to do"] = function()
  commentary.overview()
  match(text(), "^topics\nNo pull request is shown")
  match(text(), "\nTopics\n  None yet%. [^\n]+ starts one: ")
  match(text(), "\nOn the code\n  No open threads%.$")
  match(vim.wo.winbar, "Enter open  .* new topic  .*q back")
end

T["what waits for the user comes first"] = function()
  local old = os.time() - 100000
  state.add_comment({ scope = "topic", file = "", comment = "Asked", timestamp = old })
  state.add_comment({ scope = "topic", file = "", comment = "Later note" })
  state.add_comment({ file = "file.txt", line_start = 2, line_end = 2, comment = "Why?" })
  local asked = vim.tbl_filter(function(path)
    return table.concat(vim.fn.readfile(path), "\n"):find("Asked", 1, true) ~= nil
  end, files())[1]
  agent_says(asked, "Because", os.date("%Y-%m-%d %H:%M:%S", old + 60))
  commentary.overview()
  match(text(), "\nTopics · 1 waits for you\n● Asked\n    Claude, [^\n]+ · 2 comments · Because\n  Later note\n    you, [^\n]+\n")
  match(text(), "\nOn the code\n  file.txt:2\n    you, [^\n]+ · Why%?$")
  eq(vim.api.nvim_get_current_line(), "● Asked")
end

T["the cursor stays on its topic when the order changes"] = function()
  state.add_comment({ scope = "topic", file = "", comment = "First", timestamp = os.time() - 50 })
  state.add_comment({ scope = "topic", file = "", comment = "Second" })
  commentary.overview()
  eq(vim.api.nvim_get_current_line(), "  Second")
  local first = vim.tbl_filter(function(path)
    return table.concat(vim.fn.readfile(path), "\n"):find("First", 1, true) ~= nil
  end, files())[1]
  agent_says(first, "News")
  match(text(), "Topics · 1 waits for you\n● First\n")
  eq(vim.api.nvim_get_current_line(), "  Second")
end

T["topics are read, answered and deleted on their page"] = function()
  write("A plan\n\nThe text")
  commentary.overview()
  key("add_comment")
  eq(vim.api.nvim_get_current_line(), "  A plan")
  press("<CR>")
  match(text(), "^# A plan\n\n" .. vim.pesc(me) .. ", %d%d:%d%d\n\nThe text$")
  write("More")
  key("reply_comment")
  match(text(), "\n\n%-%-%-\n\n### " .. vim.pesc(me) .. " %- %d%d:%d%d\n\nMore$")
  match(vim.api.nvim_get_current_line(), "^### ")

  local topic = vim.api.nvim_get_current_buf()
  state.delete_comment(state.get_comments()[1].id, project)
  match(vim.api.nvim_buf_get_name(0), "^commentary://overview/")
  wait(function() return text():find("None yet", 1, true) ~= nil end)
  wait(function() return not vim.api.nvim_buf_is_valid(topic) end)
  press("q")
  eq(vim.api.nvim_buf_get_name(0), project .. "/file.txt")
end

T["a topic follows the conversation only at its end"] = function()
  local paragraphs = {}
  for index = 1, 60 do table.insert(paragraphs, "Line " .. index) end
  state.add_comment({ scope = "topic", file = "", comment = "Long\n\n" .. table.concat(paragraphs, "\n") })
  local root = state.get_comments()[1]
  require("commentary.topic").open(project, root.thread_id)
  press("G")
  agent_says(files()[1], "One")
  match(vim.api.nvim_get_current_line(), "^### Claude")
  eq(vim.fn.line("w$"), vim.fn.line("$"))
  -- It is on the screen, so there is no message about it.
  eq(vim.iter(messages):any(function(message) return message:find("New review comment", 1, true) ~= nil end), false)

  press("ggjj")
  local view = vim.fn.winsaveview()
  agent_says(files()[1], "Two")
  match(text(), "\nTwo$")
  eq(vim.fn.winsaveview(), view)
end

T["a topic can stay beside the code"] = function()
  state.add_comment({ scope = "topic", file = "", comment = "Beside" })
  local id = state.get_comments()[1].thread_id
  local code = vim.api.nvim_get_current_win()
  require("commentary.topic").open(project, id, { split = "right" })
  eq(#vim.api.nvim_tabpage_list_wins(0), 2)
  match(text(), "^# Beside\n")
  eq(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(code)), project .. "/file.txt")
  press("q")
  eq({ #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_get_current_win() }, { 1, code })
end

T["keys for a place in a file do not act on a page"] = function()
  commentary.overview()
  ui.show_comment_input = function() error("should not ask") end
  commentary.add_file_comment()
  match(table.concat(messages, "\n"), "This page is not a file")
  state.add_comment({ scope = "topic", file = "", comment = "A plan" })
  commentary.overview()
  press("G]r[r")
  require("commentary.reattach").start()
  match(table.concat(messages, "\n"), "A topic is not about a place in a file")
end

T["the review has topics first, and they can be edited there"] = function()
  state.add_comment({ file = "a.txt", line_start = 1, line_end = 1, comment = "On code" })
  state.add_comment({ scope = "topic", file = "", comment = "A plan\n\nText" })
  local formatter = require("commentary.formatter")
  local content = formatter.format(state.get_comments())
  match(content, "\n## A plan\n\n### Topic\n.*\n## a%.txt\n")
  local parsed = formatter.parse_markdown(content)
  eq({ parsed[1].scope, parsed[1].file, parsed[1].comment }, { "topic", "", "A plan\n\nText" })
end

T["the page says so while comments are read"] = function()
  local is_loaded = state.is_loaded
  state.is_loaded = function() return false end
  commentary.overview()
  local shown = text()
  state.is_loaded = is_loaded
  eq(shown, "Reading the comments…")
  sync()
  require("commentary.page").refresh()
  match(text(), "\nTopics\n")
end

return T
