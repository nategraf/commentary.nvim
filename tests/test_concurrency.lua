-- Changes by others: another Neovim, or a program that edits the review files.
local config = require("commentary.config")
local state = require("commentary.state")
local storage_module = require("commentary.storage.file")
local ui = require("commentary.ui")
local same, match = MiniTest.expect.equality, MiniTest.expect.match

local dir, messages
local original = { notify = vim.notify, select = vim.ui.select, input = ui.show_comment_input }

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p")
      config.setup({ comment = { storage = { backend = "file", file = { dir = dir } } } })
      state._reset()
      state.init()
      messages = {}
      vim.notify = function(message) table.insert(messages, message) end
    end,
    post_case = function()
      vim.notify, vim.ui.select, ui.show_comment_input = original.notify, original.select, original.input
      vim.cmd("silent! only")
      state._reset()
      config.setup({ comment = { storage = { backend = "memory" } } })
      vim.fn.delete(dir, "rf")
    end,
  },
})

local function add(text, line)
  return state.add_comment({ file = "a.lua", line_start = line or 1, line_end = line or 1, comment = text })
end

--- Another program: a storage of its own, without the editor's cache.
local function elsewhere()
  local storage = storage_module.open(dir)
  storage.reload()
  return storage
end

local function texts()
  return vim.tbl_map(function(comment) return comment.comment end, elsewhere().get_all())
end

--- Start a Neovim that runs Lua with `storage` for the review directory.
local function process(code)
  local script = vim.fn.tempname() .. ".lua"
  vim.fn.writefile(vim.split(string.format([[
    vim.opt.rtp:append(%q)
    require("commentary.config").setup({ comment = { storage = { backend = "file" } } })
    local dir = %q
    local storage = require("commentary.storage.file").open(dir)
    %s
  ]], vim.fn.getcwd(), dir, code), "\n"), script)
  return vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", script }, { text = true })
end

T["replies of several processes are all kept"] = function()
  local id = add("Root")
  local jobs = {}
  for worker = 1, 4 do
    jobs[worker] = process(string.format([[
      for i = 1, 15 do
        local id, reason = storage.add({ parent_id = %q, author = "w%d", timestamp = 1000 + i, comment = "r" .. i })
        assert(id, reason)
      end
    ]], id, worker))
  end
  for _, job in ipairs(jobs) do
    local result = job:wait(20000)
    same({ result.code, result.stderr }, { 0, "" })
  end
  local seen = {}
  for _, comment in ipairs(elsewhere().get_all()) do
    seen[comment.author .. comment.comment] = true
  end
  same(vim.tbl_count(seen), 61)
end

T["a process that dies does not keep the lock"] = function()
  local id = add("Root")
  local lock = require("commentary.storage.lock")
  local job = process([[
    require("commentary.storage.lock").with(dir, function()
      vim.fn.writefile({}, dir .. "/held")
      vim.uv.sleep(20000)
    end)
  ]])
  vim.wait(5000, function() return vim.fn.filereadable(dir .. "/held") == 1 end, 5)
  local timeout = lock._timeout_ms
  lock._timeout_ms = 100
  local ok, reason = state.update_comment(id, { comment = "New" })
  lock._timeout_ms = timeout
  same({ ok, reason }, { false, "locked" })
  same(texts(), { "Root" })
  job:kill(9)
  job:wait()
  same(state.update_comment(id, { comment = "New" }), true)
  same(texts(), { "New" })
end

T["an error while holding the lock releases it"] = function()
  local lock = require("commentary.storage.lock")
  MiniTest.expect.error(function() lock.with(dir, function() error("oops") end) end, "oops")
  same({ lock.with(dir, function() return 1, nil, 3 end) }, { true, 1, nil, 3 })
end

T["a write by a program without the lock is not overwritten"] = function()
  local id = add("Root")
  local path = dir .. "/" .. id .. ".md"
  local atomic = require("commentary.storage.atomic")
  local read, reads = atomic.read, 0
  atomic.read = function(...)
    local content = read(...)
    reads = reads + 1
    if reads == 1 then
      -- Right after the thread was read
      vim.fn.writefile(vim.split((content:gsub("Root", "Edited by hand")), "\n"), path)
    end
    return content
  end
  local added = state.add_reply(id, "Reply")
  atomic.read = read
  same(type(added), "string")
  same(texts(), { "Edited by hand", "Reply" })
end

T["an edit does not undo another change of the comment"] = function()
  local id = add("Original")
  local save
  ui.show_comment_input = function(callback) save = callback end
  require("commentary").edit_comment(state.get_comment(id))
  elsewhere().update(id, { comment = "Theirs" })

  local ok, message = save("Mine")
  same(ok, false)
  match(message, "changed while you edited it.*Theirs.*still here")
  same(texts(), { "Theirs" })
  -- Saving again is a decision to replace it.
  same(save("Mine"), true)
  same(texts(), { "Mine" })
end

T["an edit of a deleted comment keeps the draft"] = function()
  local id = add("Original")
  local save
  ui.show_comment_input = function(callback) save = callback end
  require("commentary").edit_comment(state.get_comment(id))
  elsewhere().delete(id)
  local ok, message = save("Mine")
  same(ok, false)
  match(message, "deleted in the meantime.*still here")
  same(texts(), {})
end

T["the draft window stays open after a conflict"] = function()
  local id = add("Original")
  vim.cmd("enew!")
  require("commentary").edit_comment(state.get_comment(id))
  local buf = vim.api.nvim_get_current_buf()
  elsewhere().update(id, { comment = "Theirs" })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Mine" })
  vim.b[buf]._commentary_submit()
  same(vim.api.nvim_get_current_buf(), buf)
  same(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "Mine" })
  vim.b[buf]._commentary_submit()
  same(vim.api.nvim_buf_is_valid(buf), false)
  same(texts(), { "Mine" })
end

T["an edit of another comment of the thread is kept"] = function()
  local id = add("Root")
  local reply = state.add_reply(id, "Reply")
  local seen = state.get_comment(id)
  elsewhere().update(reply, { comment = "Better reply" })
  same(state.update_comment(id, { comment = "Better root" }, nil, seen), true)
  same(texts(), { "Better root", "Better reply" })
end

T["a reply to a deleted thread says so"] = function()
  local id = add("Root")
  local save
  ui.show_comment_input = function(callback) save = callback end
  require("commentary").reply_to_comment(state.get_comment(id))
  elsewhere().delete(id)
  local ok, message = save("Reply")
  same(ok, false)
  match(message, "not added.*deleted.*still here")
  same(messages, {})
end

T["deletion spares replies that were not shown"] = function()
  local id = add("Root")
  local answer
  vim.ui.select = function(_, _, callback) answer = callback end
  require("commentary").delete_comment(state.get_comment(id))
  elsewhere().add({ parent_id = id, author = "Someone", comment = "New reply" })
  answer("Yes")
  match(messages[1], "not deleted: it changed")
  same(texts(), { "Root", "New reply" })

  local result = state.delete_threads({ { id = id .. "_thread", seen = { state.get_comment(id) } } })
  same({ result.threads, #result.failures }, { 0, 1 })
  same(#texts(), 2)
end

T["clear spares threads that changed after the question"] = function()
  add("Old one", 1)
  local changed = add("Old two", 2)
  local answer
  vim.ui.select = function(_, _, callback) answer = callback end
  require("commentary").clear()
  elsewhere().add({ parent_id = changed, author = "Someone", comment = "New reply" })
  elsewhere().add({ file = "b.lua", line_start = 1, line_end = 1, comment = "New thread" })
  answer("Yes")
  match(messages[1], "except 1 thread that changed")
  local left = texts()
  table.sort(left)
  same(left, { "New reply", "New thread", "Old two" })
end

T["reattaching does not undo a reattachment by others"] = function()
  local id = add("Root")
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
  local expected = state.get_comment(id)
  local other = elsewhere()
  -- Between the check and the write
  local lock = require("commentary.storage.lock")
  local with = lock.with
  lock.with = function(...)
    lock.with = with
    other.update(id, { line_start = 3, line_end = 3 })
    return with(...)
  end
  local ok = state.reattach_thread(id .. "_thread",
    { bufnr = buf, file = "a.lua", line_start = 2, line_end = 2, lines = { "two" } }, expected)
  lock.with = with
  same(ok, false)
  same(elsewhere().get(id).line_start, 3)
end

T["texts that look like the file's structure survive"] = function()
  local text = "Before\n\n---\n\n### Someone - 2026-01-02 03:04:05\n\n\\### escaped\n---\n## Comments\n```\n### x\n```\n\n---"
  local id = add(text)
  state.add_reply(id, "### Heading\n---")
  state.add_reply(id, "last")
  same(texts(), { text, "### Heading\n---", "last" })
end

T["unknown frontmatter and fenced context survive a change"] = function()
  local id = state.add_comment({
    file = "a.md", line_start = 1, line_end = 3, comment = "Root", context_lines = { "```lua", "x", "```", "## Comments" },
  })
  local path = dir .. "/" .. id .. ".md"
  local lines = vim.fn.readfile(path)
  table.insert(lines, 3, "priority: high")
  vim.fn.writefile(lines, path)
  state.add_reply(id, "Reply")
  same(vim.list_contains(vim.fn.readfile(path), "priority: high"), true)
  same(elsewhere().get(id).context_lines, { "```lua", "x", "```", "## Comments" })
end

local function preview()
  vim.cmd("enew!")
  require("commentary").preview()
  return vim.api.nvim_get_current_buf()
end

local function replace(buf, from, to)
  for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find(from, 1, true) then
      vim.api.nvim_buf_set_lines(buf, row - 1, row, false, to)
      return
    end
  end
  error("not in the preview: " .. from)
end

T["saving the preview changes only what was edited"] = function()
  local first = add("One\n\nwith a paragraph and\n\n```lua\ncode()\n```", 1)
  local reply = state.add_reply(first, "Reply")
  local second = add("Two", 2)
  local third = add("Three", 3)
  elsewhere().update(first, { author = "Someone" })
  state.sync_from_storage()
  local buf = preview()
  -- Meanwhile someone answers one comment and changes another.
  elsewhere().add({ parent_id = third, author = "Someone", comment = "Answer" })
  elsewhere().update(second, { comment = "Theirs" })

  replace(buf, "Reply", { "Better reply", "", "more" })
  replace(buf, "Three", { "Better three", "", "## a.lua", "", "### Line 9", "", "A new one" })
  vim.cmd("silent write")
  same(vim.bo[buf].modified, false)
  local result = {}
  for _, comment in ipairs(elsewhere().get_all()) do result[comment.comment] = comment end
  same(vim.tbl_count(result), 6)
  same(result["One\n\nwith a paragraph and\n\n```lua\ncode()\n```"].author, "Someone")
  same(result["Better reply\n\nmore"].parent_id, first)
  same({ result["Theirs"].id, result["Better three"].id, result["Answer"].parent_id }, { second, third, third })
  same({ result["A new one"].file, result["A new one"].line_start }, { "a.lua", 9 })
  same(result["Better reply\n\nmore"].id, reply)

  -- Saving again adds nothing.
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "" })
  vim.cmd("silent write")
  same(#elsewhere().get_all(), 6)
end

T["the preview reports what it could not change"] = function()
  local first = add("One", 1)
  local second = add("Two", 2)
  local buf = preview()
  elsewhere().update(first, { comment = "Theirs" })
  replace(buf, "One", { "Mine" })
  replace(buf, "Two", { "Also mine" })
  vim.cmd("silent! write")
  same(vim.bo[buf].modified, true)
  match(messages[#messages], "not changed.*a.lua:1: it changed")
  same({ elsewhere().get(first).comment, elsewhere().get(second).comment }, { "Theirs", "Also mine" })
end

T["removing a comment from the preview deletes it"] = function()
  add("One", 1)
  local second = add("Two", 2)
  local buf = preview()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local from
  for row, line in ipairs(lines) do
    if line == "### Line 2" then from = row end
  end
  vim.api.nvim_buf_set_lines(buf, from - 1, -1, false, {})
  vim.cmd("silent write")
  same(texts(), { "One" })
  same(elsewhere().get(second), nil)
end

T["comments can be reordered in the preview"] = function()
  local first = add("One", 1)
  add("Two", 2)
  local buf = preview()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local from, to
  for row, line in ipairs(lines) do
    if line == "### Line 1" then from = row end
    if line == "### Line 2" then to = row end
  end
  local moved = vim.list_slice(lines, from, to - 1)
  vim.api.nvim_buf_set_lines(buf, from - 1, to - 1, false, {})
  vim.api.nvim_buf_set_lines(buf, -1, -1, false, vim.list_extend({ "" }, moved))
  vim.cmd("silent write")
  same(#texts(), 2)
  same(elsewhere().get(first).comment, "One")
end

T["a preview in the minimal format is not saved"] = function()
  add("One", 1)
  config.setup({ output = { format = "minimal" }, comment = { storage = { backend = "file", file = { dir = dir } } } })
  local buf = preview()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x" })
  vim.cmd("silent! write")
  same(vim.bo[buf].modified, true)
  same(texts(), { "One" })
end

return T
