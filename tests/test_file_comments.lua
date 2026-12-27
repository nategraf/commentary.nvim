-- Comments on a file as a whole.
local config = require("commentary.config")
local state = require("commentary.state")
local commentary = require("commentary")
local formatter = require("commentary.formatter")
local list = require("commentary.list")
local ui = require("commentary.ui")
local same, match = MiniTest.expect.equality, MiniTest.expect.match

local repo, messages, cwd
local original = { notify = vim.notify, input = ui.show_comment_input, select = vim.ui.select, list = ui.show_comment_list }

local function git(...)
  local result = vim.system({ "git", "-C", repo, "-c", "user.name=T", "-c", "user.email=t@example.com", ... }):wait()
  assert(result.code == 0, result.stderr)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      repo = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/file-comments"
      vim.fn.mkdir(repo, "p")
      git("init", "-q")
      vim.fn.writefile({ "one", "two", "three" }, repo .. "/a.lua")
      vim.fn.writefile({ "other" }, repo .. "/b.lua")
      git("add", ".")
      git("commit", "-qm", "First")
      cwd = vim.fn.getcwd()
      vim.fn.chdir(repo)
      config.setup({ comment = { storage = { backend = "file" } }, ui = { margin = { enabled = false } } })
      state._reset()
      state.init()
      messages = {}
      vim.notify = function(message) table.insert(messages, message) end
      vim.cmd("edit! " .. repo .. "/a.lua")
    end,
    post_case = function()
      vim.notify, ui.show_comment_input = original.notify, original.input
      vim.ui.select, ui.show_comment_list = original.select, original.list
      vim.cmd("silent! %bwipeout!")
      state._reset()
      vim.fn.chdir(cwd)
      config.setup({ comment = { storage = { backend = "memory" } } })
      vim.fn.delete(repo, "rf")
    end,
  },
})

local function type_comment(text, action)
  ui.show_comment_input = function(callback) callback(text) end
  action()
end

local function add(text)
  type_comment(text or "About the file", commentary.add_file_comment)
  return state.get_file_comments(repo .. "/a.lua")[1]
end

local function add_line(line, text)
  return state.add_comment({ file = "a.lua", line_start = line, line_end = line, comment = text })
end

T["is stored without lines and read back"] = function()
  local comment = add()
  same(messages, { "Comment added to a.lua" })
  same({ comment.scope, comment.file, comment.line_start, comment.line_end }, { "file", "a.lua", nil, nil })
  local content = table.concat(vim.fn.readfile(repo .. "/.commentary/" .. comment.id .. ".md"), "\n")
  match(content, "\nscope: file\nfile: a.lua\nanchor: ")
  same(content:find("line_start", 1, true), nil)
  state.sync_from_storage()
  same(#state.get_file_comments("a.lua"), 1)
end

T["a review file without lines is about the file"] = function()
  vim.fn.mkdir(repo .. "/.commentary")
  vim.fn.writefile({ "---", "file: a.lua", "---", "", "## Comments", "", "### X - 2026-01-01 00:00:00", "", "Hi" },
    repo .. "/.commentary/by-hand.md")
  state.sync_from_storage()
  same(state.get_file_comments("a.lua")[1].comment, "Hi")
end

T["is attached to the file, wherever it is renamed to"] = function()
  local comment = add()
  vim.cmd("silent! %bwipeout!")
  git("mv", "a.lua", "c.lua")
  state.sync_from_storage()
  same(#state.get_file_comments("a.lua"), 0)
  same(state.get_file_comments("c.lua")[1].id, comment.id)
  git("rm", "-qf", "c.lua")
  state.sync_from_storage()
  local detached = state.get_comments()[1]
  same({ detached.anchor_status, detached.anchor_reason, detached.line_start }, { "detached", "missing-file", nil })
end

T["has no sign and is not a stop for the navigation"] = function()
  add()
  same(vim.fn.sign_getplaced(vim.fn.bufnr(), { group = "CommentarySigns" })[1].signs, {})
  same(commentary.next_comment(), false)
  add_line(3, "Line")
  commentary.next_comment()
  same(vim.api.nvim_win_get_cursor(0)[1], 3)
  same(#state.get_comments_at_location("a.lua", 1), 0)
end

T["is announced at the top of the file"] = function()
  add("About the file")
  local texts = {}
  local ns = vim.api.nvim_get_namespaces().CommentaryVirtualText
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    table.insert(texts, { mark[2], mark[4].virt_text[1][1] })
  end
  same(#texts, 1)
  same(texts[1][1], 0)
  match(texts[1][2], "File: About the file")
end

T["the commands at the cursor find it on line 1 only"] = function()
  local comment = add()
  add_line(2, "Line")
  local shown
  ui.show_comment_list = function(comments) shown = vim.tbl_map(function(c) return c.comment end, comments) end
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  commentary.show_comment_at_cursor()
  same(shown, nil)
  commentary.reply_to_comment_at_cursor()
  same(messages[#messages], "No comment at cursor position")
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  commentary.show_comment_at_cursor()
  same(shown, { "About the file" })
  type_comment("Reply", commentary.reply_to_comment_at_cursor)
  commentary.show_comment_at_cursor()
  same(shown, { "About the file", "Reply" })
  same(#state.get_file_comments("a.lua"), 2)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  commentary.show_comment_at_cursor()
  same(shown, { "Line" })

  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local labels
  vim.ui.select = function(items, options, callback)
    labels = vim.tbl_map(options.format_item or tostring, items)
    callback(items[1])
  end
  type_comment("Edited", commentary.edit_comment_at_cursor)
  match(labels[1], "^File %[.*%]: About the file")
  same(state.get_comment(comment.id).comment, "Edited")
  commentary.delete_comment_at_cursor()
  same(#state.get_file_comments("a.lua"), 0)
  same(#state.get_comments(), 1)
end

T["line 1 offers its own comments as well"] = function()
  add_line(1, "Line")
  add()
  local labels
  vim.ui.select = function(items, options) labels = vim.tbl_map(options.format_item, items) end
  commentary.edit_comment_at_cursor()
  same(#labels, 2)
  match(labels[1], "About the file")
  match(labels[2], "Line")
end

T["the picker shows it before the lines of its file"] = function()
  add_line(1, "Line")
  add()
  local threads = require("commentary.thread").build_thread_tree(state.get_comments())
  local entries = vim.tbl_map(list._format_telescope_thread_entry, list._sort_thread_list(threads, "file"))
  same(entries, { "a.lua: About the file", "a.lua:1: Line" })
end

T["opening it does not move the cursor in the file"] = function()
  local comment = add()
  vim.api.nvim_win_set_cursor(0, { 2, 1 })
  same(list._jump_to_comment(comment), true)
  same(vim.api.nvim_win_get_cursor(0), { 2, 1 })
end

T["is in the exported review, and can be edited in the preview"] = function()
  add_line(2, "Line")
  local comment = add()
  local content = formatter.format(state.get_comments())
  match(content, "## a.lua\n\n### File\n.*About the file\n\n### Line 2\n")
  same(vim.tbl_map(function(c) return { c.scope or "", c.line_start or 0, c.comment } end, formatter.parse(content)),
    { { "file", 0, "About the file" }, { "", 2, "Line" } })

  commentary.preview()
  vim.cmd("silent %s/About the file/Changed/")
  vim.fn.append(vim.fn.line("$"), { "", "## b.lua", "", "### File", "", "On another file" })
  vim.cmd("silent write")
  same(state.get_comment(comment.id).comment, "Changed")
  same(state.get_file_comments("b.lua")[1].comment, "On another file")

  config.setup({ output = { format = "minimal" }, comment = { storage = { backend = "file" } } })
  same(formatter.format({ state.get_comment(comment.id) }), "a.lua: Changed")
end

T["can be moved to another file"] = function()
  local comment = add()
  state.add_reply(comment.id, "Reply")
  vim.cmd("edit " .. repo .. "/b.lua")
  vim.ui.select = function(items, _, callback) callback(items[1]) end
  commentary.reattach_thread()
  same(#state.get_file_comments("a.lua"), 0)
  same(vim.tbl_map(function(c) return { c.scope, c.comment } end, state.get_file_comments("b.lua")),
    { { "file", "About the file" }, { "file", "Reply" } })
end

T["is resolved in the background too, with the margin on"] = function()
  add()
  add_line(1, "Line")
  state._reset()
  config.setup({ comment = { storage = { backend = "file" } }, ui = { margin = { enabled = true, narrow = "below" } } })
  state.init(true)
  local done
  state.request_sync(function() done = true end)
  vim.wait(10000, function() return done end, 5)
  same(#state.get_file_comments("a.lua"), 1)
  vim.wait(50)
  local lines = {}
  local ns = vim.api.nvim_get_namespaces().CommentaryMarginBelow
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines) do table.insert(lines, line[3][1]) end
  end
  same({ lines[1], lines[3] }, { "About the file", "Line" })
  match(lines[2], "on the file$")
  require("commentary.watch").stop()
end

T["a buffer without a file has no file comments"] = function()
  vim.cmd("enew")
  commentary.add_file_comment()
  same(messages, { "This buffer is not a file" })
end

return T
