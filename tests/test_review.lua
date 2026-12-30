-- Staging comments and sending them, to the stand-in for GitHub in fake_github.lua.
local anchor = require("commentary.anchor")
local commentary = require("commentary")
local forge = require("commentary.forge")
local list = require("commentary.list")
local refresh = require("commentary.refresh")
local state = require("commentary.state")
local ui = require("commentary.ui")
local eq, match = MiniTest.expect.equality, MiniTest.expect.match
local original = { cwd = vim.fn.getcwd(), notify = vim.notify, select = vim.ui.select, path = vim.env.PATH,
  confirm = vim.fn.confirm, input = ui.show_comment_input }
local directory, project, base, head, messages, title

local function git(...)
  local result = vim.system({ "git", "-C", project, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... },
    { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

local function commit(name, lines)
  vim.fn.writefile(lines, project .. "/" .. name)
  git("add", name)
  git("commit", "-q", "-m", "Change " .. name)
  return git("rev-parse", "HEAD")
end

local function wait(predicate)
  assert(vim.wait(20000, predicate, 10), "timed out: " .. vim.inspect(messages))
end

local function sync()
  local done = false
  state.request_sync(function() done = true end)
  wait(function() return done and not refresh.is_running() end)
end

local function settle()
  wait(function() return not forge.is_running() end)
  sync()
end

local function remote(changes)
  local path = directory .. "/state.json"
  local ok, lines = pcall(vim.fn.readfile, path)
  local data = ok and vim.json.decode(table.concat(lines, "\n"), { luanil = { object = true, array = true } }) or {}
  if changes then
    data = vim.tbl_extend("force", data, changes)
    vim.fn.writefile({ vim.json.encode(data) }, path)
  end
  return data
end

local function remote_thread(id, line, body, mine)
  return { id = id, isResolved = false, isOutdated = false, path = "file.txt", line = line, originalLine = line,
    diffSide = "RIGHT", subjectType = "LINE", comments = { pageInfo = { hasNextPage = false }, nodes = { {
      id = id .. "C", fullDatabaseId = "99", body = body, createdAt = "2026-01-01T00:00:00Z", url = "u",
      state = mine and "PENDING" or "SUBMITTED", isMinimized = false, viewerDidAuthor = mine or false,
      author = { login = mine and "me" or "octocat" }, originalCommit = { oid = head }, diffHunk = "" } } } }
end

local function fetch()
  commentary.fetch(7)
  settle()
end

--- Comment on lines of the current buffer, and stage it.
local function add(first, last, text, stage, file)
  file = file or "file.txt"
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local context = { bufnr = 0, root = project, file = file, line_start = first, line_end = last,
    lines = vim.list_slice(lines, first, last), before_lines = vim.list_slice(lines, math.max(1, first - 3), first - 1),
    after_lines = vim.list_slice(lines, last + 1, last + 3) }
  context.bufnr = vim.api.nvim_get_current_buf()
  local id = state.add_comment({ file = file, root = project, line_start = first, line_end = last,
    context_lines = context.lines, comment = text, anchor = anchor.capture(context) })
  sync()
  if stage ~= false then commentary.stage_comment(state.get_comment(id, project)) end
  return id
end

--- Finish the review with a choice that starts with `label`.
local function finish(label, summary)
  local offered
  vim.ui.select = function(items, options, callback)
    title, offered = options.prompt, vim.tbl_map(options.format_item, items)
    for index, name in ipairs(offered) do
      if vim.startswith(name, label) then return callback(items[index]) end
    end
    callback(nil)
  end
  ui.show_comment_input = function(_, _, _, _, submit) return submit(summary or "") end
  commentary.finish_review()
  settle()
  return offered
end

local function texts()
  local result = vim.tbl_map(function(item) return require("commentary.utils").author_label(item):gsub("^" .. vim.env.USER, "I")
    .. ": " .. item.comment end, state.get_comments())
  table.sort(result)
  return result
end

local function said(text)
  return vim.iter(messages):any(function(message) return message:find(text, 1, true) ~= nil end)
end

local function change_names()
  return vim.tbl_map(function(item) return item.name end, remote().changes or {})
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    vim.o.swapfile = false
    vim.env.USER = vim.env.USER or "tester"
    messages, title = {}, nil
    vim.notify = function(message) table.insert(messages, message) end
    local tests = original.cwd .. "/tests"
    directory = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/review"
    project = directory .. "/project"
    vim.fn.mkdir(project, "p")
    vim.fn.mkdir(directory .. "/bin", "p")
    vim.fn.writefile({ "#!/bin/sh", "cd '" .. directory .. "' && exec '" .. vim.v.progpath .. "' -u NONE -n -i NONE -l '"
      .. tests .. "/fake_github.lua' \"$@\"" }, directory .. "/bin/gh")
    vim.uv.fs_chmod(directory .. "/bin/gh", 493)
    vim.env.PATH = directory .. "/bin:" .. original.path
    git("init", "-q", "-b", "main")
    local lines = {}
    for line = 1, 30 do lines[line] = "line " .. line end
    base = commit("file.txt", lines)
    git("remote", "add", "origin", "git@github.com:o/r.git")
    lines[10], lines[11] = "new 10", "new 11"
    head = commit("file.txt", lines)
    remote({ head = head, base = base, commits = { head }, first = 7, last = 14, threads = { remote_thread("T1", 10, "Why?") } })
    vim.fn.chdir(project)
    state._reset()
    commentary.setup({ comment = { storage = { backend = "file" } } })
    vim.cmd("edit " .. project .. "/file.txt")
    fetch()
  end,
  post_case = function()
    wait(function() return not forge.is_running() and not refresh.is_running() end)
    vim.notify, vim.ui.select, vim.env.PATH = original.notify, original.select, original.path
    vim.fn.confirm, ui.show_comment_input = original.confirm, original.input
    vim.cmd("silent! %bwipeout!")
    state._reset()
    vim.fn.chdir(original.cwd)
    vim.fn.delete(directory, "rf")
  end,
} })

T["staging is kept with the comment, and shown"] = function()
  local id = add(10, 10, "Rename this")
  local file = table.concat(vim.fn.readfile(vim.fn.glob(project .. "/.commentary/*.md")), "\n")
  match(file, '<!%-%- commentary: {"staged":"https://github.com/o/r/pull/7"} %-%->')
  sync()
  eq(#state.get_staged_comments(project), 1)
  eq(texts(), { "I (staged): Rename this", "octocat on GitHub: Why?" })
  local threads = list._sort_thread_list(require("commentary.thread").build_thread_tree(state.get_comments()), "file")
  local item = vim.iter(threads):find(function(entry) return not entry.data.root_comment.source end)
  match(list._format_telescope_thread_entry(item), "%[staged%] Rename this")
  list._stage_threads({ item })
  eq(#state.get_staged_comments(project), 0)
  match(list._format_telescope_thread_entry(item), "10: Rename this")
  eq(require("commentary.utils").is_staged(state.get_comment(id, project)), false)
  eq(change_names(), {})
end

T["only comments that can be sent are staged"] = function()
  commentary.stage_comment(state.get_comment("T1C", project))
  eq(said("on GitHub already"), true)
  local id = add(10, 10, "Question", false)
  local reply = state.add_reply(id, "Local answer", project)
  commentary.stage_comment(state.get_comment(reply, project))
  eq(said("Only the first comment"), true)
  eq(#state.get_staged_comments(project), 0)
end

T["a review of new threads is one request"] = function()
  add(10, 11, "Two lines")
  add(12, 12, "One line")
  add(13, 13, "Private", false)
  local offered = finish("Request changes", "Please fix")
  eq(title, "Review of GitHub #7, with 2 staged comments:")
  eq(#offered, 5)
  eq(change_names(), { "start" })
  local input = remote().changes[1].input
  eq({ input.commitOID, input.event, input.body }, { head, "REQUEST_CHANGES", "Please fix" })
  table.sort(input.threads, function(a, b) return a.line < b.line end)
  eq(input.threads, {
    { path = "file.txt", line = 11, side = "RIGHT", startLine = 10, startSide = "RIGHT", body = "Two lines" },
    { path = "file.txt", line = 12, side = "RIGHT", body = "One line" },
  })
  eq(texts(), { "I: Private", "me on GitHub: One line", "me on GitHub: Two lines", "octocat on GitHub: Why?" })
  eq(#vim.fn.glob(project .. "/.commentary/*.md", false, true), 1)
  eq(said("Your review of GitHub #7 is submitted"), true)
end

T["answers and comments on files are added to a pending review"] = function()
  state.add_reply("T1C", "Because", project)
  sync()
  commentary.stage_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Because" end))
  ui.show_comment_input = function(callback) callback("Split it") end
  commentary.add_file_comment()
  sync()
  commentary.stage_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Split it" end))
  add(12, 12, "One line")
  finish("Comment")
  eq(change_names()[1], "start")
  eq(change_names()[4], "submit")
  eq(#remote().changes, 4)
  eq(remote().submitted, { event = "COMMENT" })
  eq(texts(), { "me on GitHub: Because", "me on GitHub: One line", "me on GitHub: Split it", "octocat on GitHub: Why?" })
  eq(#remote().threads, 3)
end

T["drafts are sent without finishing, and more can be added"] = function()
  add(10, 10, "First")
  finish("Send as drafts")
  eq(remote().submitted, nil)
  eq(texts(), { "me on GitHub (pending): First", "octocat on GitHub: Why?" })
  add(12, 12, "Second")
  finish("Approve")
  eq(title, "Review of GitHub #7, with 1 staged comment and 1 draft from GitHub:")
  eq(change_names(), { "start", "thread", "submit" })
  eq(remote().submitted, { event = "APPROVE" })
  eq(texts(), { "me on GitHub: First", "me on GitHub: Second", "octocat on GitHub: Why?" })
end

T["nothing is sent twice after a failure"] = function()
  for _, fail in ipairs({ { at = 1 }, { at = 1, after = true }, { at = 2 }, { at = 2, after = true }, { at = 3 } }) do
    remote({ changes = {}, threads = { remote_thread("T1", 10, "Why?") }, fail = fail })
    fetch()
    add(12, 12, "New")
    state.add_reply("T1C", "Because", project)
    sync()
    commentary.stage_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Because" end))
    messages = {}
    finish("Comment")
    eq({ fail, said("The review is not finished") }, { fail, true })
    remote({ fail = {} })
    finish("Comment", "Summary")
    eq({ fail, texts() }, { fail, { "me on GitHub: Because", "me on GitHub: New", "octocat on GitHub: Why?" } })
    eq(remote().submitted, { event = "COMMENT", body = "Summary" })
    eq(vim.fn.glob(project .. "/.commentary/*.md"), "")
  end
end

T["local replies stay below a comment that was sent"] = function()
  local id = add(12, 12, "Is this right?")
  state.add_reply(id, "Agent: yes", project)
  state.add_reply(id, "Me: thanks", project)
  sync()
  finish("Comment")
  eq(texts(), { "I: Agent: yes", "I: Me: thanks", "me on GitHub: Is this right?", "octocat on GitHub: Why?" })
  eq(#remote().threads, 2)
  local threads = require("commentary.thread").build_thread_tree(state.get_comments())
  eq(vim.tbl_count(threads), 2)
  eq(#vim.fn.glob(project .. "/.commentary/*.md", false, true), 1)
end

T["comments that cannot be placed stop the review, and nothing is sent"] = function()
  add(25, 25, "Far away")
  add(12, 12, "Near")
  vim.api.nvim_buf_set_lines(0, 9, 10, false, { "not committed" })
  add(10, 10, "On new text")
  finish("Comment")
  eq(change_names(), {})
  eq(said("Nothing was sent"), true)
  eq({ said("file.txt:25: Far away\n  it has to start and end within 3 lines of a change"), said("On new text\n  its lines are not like that") },
    { true, true })
  eq(#state.get_staged_comments(project), 3)
  eq(vim.tbl_map(function(item) return item.lnum end, vim.fn.getqflist()), { 10, 25 })
end

T["staging warns about a comment that cannot be sent, without the network"] = function()
  vim.fn.delete(directory .. "/bin/gh")
  add(12, 12, "Near")
  add(25, 25, "Far away")
  wait(function() return said("cannot be sent") end)
  eq(messages[#messages], "Staged, but this cannot be sent as it is:\nfile.txt:25: Far away\n"
    .. "  it has to start and end within 3 lines of a change of the pull request")
  eq(#state.get_staged_comments(project), 2)
end

T["lines are those of the reviewed commit"] = function()
  -- A local commit on top moves them, and so do unsaved changes.
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  table.insert(lines, 1, "local")
  commit("file.txt", lines)
  vim.cmd("silent edit!")
  sync()
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "unsaved", "unsaved" })
  eq(vim.fn.getline(14), "new 11")
  add(14, 14, "Moved")
  finish("Comment")
  local input = remote().changes[1].input
  eq({ input.commitOID, input.threads[1].line }, { head, 11 })
end

T["one comment is sent alone after a question"] = function()
  local id = add(12, 12, "Quick note", false)
  local asked
  vim.fn.confirm = function(prompt) asked = prompt return 2 end
  commentary.submit_comment(state.get_comment(id, project))
  settle()
  match(asked, "GitHub #7 now, under your name%?\nChange lines\n\nfile.txt:12\nQuick note")
  eq(change_names(), {})
  vim.fn.confirm = function() return 1 end
  commentary.submit_comment(state.get_comment(id, project))
  settle()
  eq(remote().changes, { { name = "repos/o/r/pulls/7/comments",
    input = { body = "Quick note", commit_id = head, path = "file.txt", line = 12, side = "RIGHT" } } })
  state.add_reply("T1C", "Because", project)
  sync()
  commentary.submit_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Because" end))
  settle()
  eq(remote().changes[2], { name = "repos/o/r/pulls/7/comments/99/replies", input = { body = "Because" } })
  eq(texts(), { "me on GitHub: Because", "me on GitHub: Quick note", "octocat on GitHub: Why?" })
end

T["a pending review prevents a comment alone"] = function()
  add(10, 10, "First")
  finish("Send as drafts")
  local id = add(12, 12, "Alone", false)
  vim.fn.confirm = function() return 1 end
  commentary.submit_comment(state.get_comment(id, project))
  settle()
  eq(said("The comment was not sent, and is still here:\nYou have an unfinished review"), true)
  eq(change_names(), { "start" })
  eq(state.get_comment(id, project).comment, "Alone")
  messages = {}
  state.add_reply("T1C", "Because", project)
  sync()
  commentary.submit_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Because" end))
  settle()
  eq(said("You have an unfinished review"), true)
  eq(change_names(), { "start" })
end

T["an unfinished review of an older commit is left alone"] = function()
  remote({ review = { id = "R", viewerDidAuthor = true, commit = { oid = base } } })
  add(12, 12, "New")
  finish("Comment")
  eq(change_names(), {})
  eq(said("is about an older commit"), true)
end

T["it is said when a comment is by someone else here"] = function()
  local id = add(12, 12, "By an agent")
  state.update_comment(id, { author = "Claude" }, project)
  sync()
  finish("nothing")
  eq(title, "Review of GitHub #7, with 1 staged comment (some by Claude, sent under your name):")
  local asked
  vim.fn.confirm = function(prompt) asked = prompt return 2 end
  commentary.submit_comment(state.get_comment(id, project))
  match(asked, "^Send this comment by Claude to GitHub #7 now, under your name")
end

T["comments go where the pull request changed something, by the rules of the forge"] = function()
  -- Two commits, so that the pull request renames and changes files.
  local lines = {}
  for line = 1, 60 do lines[line] = "text " .. line end
  git("reset", "-q", "--hard", base)
  for _, name in ipairs({ "old [name].txt", "hunks.txt", "mode.sh" }) do commit(name, lines) end
  local start = git("rev-parse", "HEAD")
  git("mv", "old [name].txt", "new [name].txt")
  lines[30] = "changed"
  commit("new [name].txt", lines)
  lines[30] = "text 30"
  -- One line between the first two hunks, and two before the third
  lines[10], lines[18], lines[27] = "changed", "changed", "changed"
  commit("hunks.txt", lines)
  vim.uv.fs_chmod(project .. "/mode.sh", 493)
  local newest = commit("mode.sh", vim.fn.readfile(project .. "/mode.sh"))
  -- Settings of the user that change how Git shows this
  git("config", "diff.context", "10")
  git("config", "diff.interHunkContext", "10")
  git("config", "diff.renames", "false")
  remote({ head = newest, base = start, commits = { newest }, threads = {} })
  fetch()
  local places = {
    { "new [name].txt", 26, 26 }, { "new [name].txt", 27, 33, true }, { "new [name].txt", 34, 34 },
    { "hunks.txt", 6, 6 }, { "hunks.txt", 7, 14, true }, { "hunks.txt", 10, 27, true }, { "hunks.txt", 22, 22 },
    { "hunks.txt", 22, 24 }, { "mode.sh", 2, 2 },
  }
  for _, place in ipairs(places) do
    vim.cmd("edit " .. vim.fn.fnameescape(project .. "/" .. place[1]))
    add(place[2], place[3], table.concat(place, " ", 1, 3), true, place[1])
  end
  messages = {}
  finish("Comment")
  eq(change_names(), {})
  eq({ said("Nothing was sent"), said("… and 1 more") }, { true, true })
  for _, place in ipairs(places) do
    local refused = vim.iter(vim.fn.getqflist()):any(function(item)
      return item.lnum == place[2] and vim.endswith(vim.api.nvim_buf_get_name(item.bufnr), "/" .. place[1])
    end)
    eq({ place, refused }, { place, not place[4] })
  end
end

T["comments staged for another pull request are left out"] = function()
  add(12, 12, "For seven")
  -- The same commit, but now it is in pull request 8
  vim.fn.delete(project .. "/.commentary/remote", "rf")
  local fake = vim.fn.readfile(original.cwd .. "/tests/fake_github.lua")
  for index, line in ipairs(fake) do fake[index] = line:gsub("number = 7", "number = 8"):gsub("pull/7", "pull/8") end
  vim.fn.writefile(fake, directory .. "/fake_github.lua")
  vim.fn.writefile({ "#!/bin/sh", "cd '" .. directory .. "' && exec '" .. vim.v.progpath
    .. "' -u NONE -n -i NONE -l fake_github.lua \"$@\"" }, directory .. "/bin/gh")
  commentary.fetch(8)
  settle()
  add(11, 11, "For eight")
  finish("Comment")
  eq(title, "Review of GitHub #8, with 1 staged comment, without 1 for other pull requests:")
  eq(#remote().changes[1].input.threads, 1)
  eq(vim.tbl_map(function(item) return item.comment end, state.get_staged_comments(project)), { "For seven" })
end

T["comments stay when the pull request is rewritten"] = function()
  add(12, 12, "Mine")
  local old = head
  git("switch", "-q", "--detach", base)
  local rewritten = commit("other.txt", { "other" })
  git("switch", "-q", "--detach", old)
  remote({ head = rewritten, commits = { rewritten } })
  messages = {}
  forge.fetch(project, 7, { again = true })
  settle()
  eq(said("Its commits were rewritten"), true)
  eq(state.get_pull(project).number, 7)
  eq(texts(), { "I (staged): Mine", "octocat on GitHub: Why?" })
  -- Not before the user saw the comments at a commit that is in the pull request now.
  local refusal = "git fetch origin pull/7/head && git switch --detach FETCH_HEAD"
  eq(finish("Comment"), nil)
  eq(said(refusal), true)
  messages = {}
  add(11, 11, "Late")
  wait(function() return said("Staged, but this cannot be sent as it is") and said(refusal) end)
  -- Also not if a commit below the old one is still in it.
  remote({ head = rewritten, commits = { base, rewritten } })
  messages = {}
  eq(finish("Approve"), nil)
  eq({ said(refusal), change_names() }, { true, {} })
  -- An answer has no place in the code.
  state.add_reply("T1C", "Because", project)
  sync()
  vim.fn.confirm = function() return 1 end
  commentary.submit_comment(vim.iter(state.get_comments()):find(function(item) return item.comment == "Because" end))
  settle()
  eq(#change_names(), 1)
  -- With the rewritten commits checked out, the comments are placed there.
  git("switch", "-q", "--detach", rewritten)
  vim.cmd("silent edit!")
  settle()
  messages = {}
  finish("Comment")
  eq({ said(refusal), said("the pull request does not change this file") }, { false, true })
end

T["a review needs a commit of the pull request, not just any that shows it"] = function()
  git("switch", "-q", "--detach", base)
  vim.cmd("silent edit!")
  fetch()
  eq(state.get_pull(project).number, 7)
  eq(finish("Approve"), nil)
  eq(said("the checked out commit is not in the pull request"), true)
end

T["only the submit key submits the review"] = function()
  ui.show_comment_input = original.input
  vim.ui.select = function(items, _, callback) callback(items[2]) end
  commentary.finish_review()
  settle()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Good" })
  vim.cmd("write")
  vim.cmd("quit")
  settle()
  eq(change_names(), {})
  eq(said("not submitted yet"), true)
  commentary.finish_review()
  settle()
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "Good" })
  vim.cmd("write")
  commentary.get_input_buffer_functions(0).submit()
  settle()
  eq(remote().submitted, { event = "APPROVE", body = "Good" })
end

T["GitHub may fail once when it is only read"] = function()
  remote({ fail_reads = 1, threads = {} })
  fetch()
  eq(texts(), {})
  remote({ fail_reads = 2 })
  messages = {}
  fetch()
  eq(said("Something went wrong"), true)
end

T["Neovim waits for comments that are being sent"] = function()
  add(12, 12, "Last words")
  local finished = forge.finish_sending
  vim.ui.select = function(items, _, callback) callback(items[4]) end
  commentary.finish_review()
  wait(function() return not forge.is_running() or said("Sending the review") end)
  wait(function() return said("Sending the review") end)
  finished()
  eq(#remote().threads, 2)
  eq(#state.get_staged_comments(project), 0)
end

T["comments that GitHub does not show at once are waited for"] = function()
  local id = add(12, 12, "Slow")
  state.add_reply(id, "Local", project)
  sync()
  remote({ lag = 2 })
  finish("Comment")
  eq(texts(), { "I: Local", "me on GitHub: Slow", "octocat on GitHub: Why?" })
  eq(vim.tbl_count(require("commentary.thread").build_thread_tree(state.get_comments())), 2)
end

T["staging in the thread window shows it there"] = function()
  add(12, 12, "Look", false)
  vim.api.nvim_win_set_cursor(0, { 12, 0 })
  commentary.show_comment_at_cursor()
  local window = vim.api.nvim_get_current_win()
  match(vim.fn.getline(1), "^### " .. vim.env.USER .. " %- ")
  vim.fn.maparg("<leader>ra", "n", false, true).callback()
  eq(vim.api.nvim_get_current_win(), window)
  match(vim.fn.getline(1), "%(staged%)")
  eq(#state.get_staged_comments(project), 1)
  vim.fn.maparg("<leader>ra", "n", false, true).callback()
  eq(vim.fn.getline(1):find("staged"), nil)
end

T["a comment on an old version goes to the same line of the file"] = function()
  -- What Fugitive does for the left side of a diff
  local real = project .. "/file.txt"
  vim.cmd("function! FugitiveReal(...) abort\nreturn " .. vim.fn.string(real) .. "\nendfunction")
  local old = vim.fn.systemlist({ "git", "-C", project, "show", base .. ":file.txt" })
  vim.cmd("enew")
  vim.api.nvim_buf_set_name(0, "fugitive://" .. project .. "/.git//" .. base .. "/file.txt")
  table.insert(old, 1, "removed since")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, old)
  vim.bo.buftype = "nowrite"
  local opened = 0
  ui.show_comment_input = function(callback) opened = opened + 1 return callback("From the left") end
  for _, line in ipairs({ 1, 11 }) do
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    commentary.add_comment()
  end
  eq(opened, 0)
  eq(said("These lines changed since this version"), true)
  vim.api.nvim_win_set_cursor(0, { 14, 0 })
  commentary.add_comment()
  sync()
  local comment = vim.iter(state.get_comments()):find(function(item) return not item.source end)
  eq({ comment.file, comment.line_start, comment.anchor.base_line_start }, { "file.txt", 13, 13 })
  eq(comment.anchor.before, { "new 10", "new 11", "line 12" })
  vim.cmd("delfunction FugitiveReal")
end

T["the choices fit the review"] = function()
  eq(finish("nothing"), { "Comment, without a verdict", "Approve", "Request changes" })
  finish("Request changes", " ")
  eq(change_names(), {})
  finish("Approve")
  eq(remote().submitted, { event = "APPROVE" })
  remote({ own = true, submitted = {} })
  add(12, 12, "New")
  eq(finish("nothing"), { "Comment, without a verdict", "Send as drafts, and finish on the website",
    "Show the staged comments first" })
end

T["a comment that changes while it is sent is kept"] = function()
  local id = add(12, 12, "Old text")
  local seen = state.get_comment(id, project)
  state.update_comment(id, { comment = "New text" }, project)
  eq(#state.hand_over(project, { { comment = seen, thread = "T9" } }), 1)
  eq(state.get_comment(id, project).comment, "New text")
  eq(#state.get_staged_comments(project), 0)
end

return T
