-- Comments of pull requests, with a program in place of gh that answers from files.
local commentary = require("commentary")
local forge = require("commentary.forge")
local github = require("commentary.forge.github")
local list = require("commentary.list")
local refresh = require("commentary.refresh")
local state = require("commentary.state")
local eq, match = MiniTest.expect.equality, MiniTest.expect.match
local original = { cwd = vim.fn.getcwd(), notify = vim.notify, select = vim.ui.select, path = vim.env.PATH,
  input = require("commentary.ui").show_comment_input }
local directory, project, first, head, messages

local function git(...)
  local result = vim.system({ "git", "-C", project, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... },
    { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

local function commit(lines, message)
  vim.fn.writefile(lines, project .. "/file.txt")
  git("add", "file.txt")
  git("commit", "-q", "-m", message)
  return git("rev-parse", "HEAD")
end

local function wait(predicate)
  assert(vim.wait(10000, predicate, 10), "timed out")
end

local function sync()
  local done = false
  state.request_sync(function() done = true end)
  wait(function() return done and not refresh.is_running() end)
end

local function comment(id, body, fields)
  return vim.tbl_extend("force", {
    id = id, body = body, createdAt = "2026-12-16T11:31:00Z", url = "https://github.com/o/r/pull/7#" .. id,
    state = "SUBMITTED", isMinimized = false, viewerDidAuthor = false, author = { login = "octocat" },
    originalCommit = { oid = head }, diffHunk = "@@ -1,3 +1,4 @@\n one\n+new\n two",
  }, fields or {})
end

local function thread(id, line, comments, fields)
  return vim.tbl_extend("force", {
    id = id, isResolved = false, isOutdated = false, path = "file.txt", line = line, originalLine = line,
    diffSide = "RIGHT", subjectType = "LINE",
    comments = { pageInfo = { hasNextPage = false }, nodes = comments },
  }, fields or {})
end

--- Say what the forge answers to the next questions, the last one repeatedly.
local function answer(...)
  vim.fn.delete(directory .. "/answers", "rf")
  vim.fn.mkdir(directory .. "/answers", "p")
  for index, data in ipairs({ ... }) do
    vim.fn.writefile({ vim.json.encode(data.errors and data or { data = data }) }, directory .. "/answers/" .. index)
  end
end

local function questions()
  return vim.tbl_map(function(path)
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end, vim.fn.glob(directory .. "/answers/*.question", false, true))
end

local function pull(threads, fields, after)
  return { repository = { pullRequest = vim.tbl_extend("force", {
    number = 7, title = "Add a line", url = "https://github.com/o/r/pull/7", state = "OPEN", headRefOid = head,
    commits = { nodes = { { commit = { oid = head } } } },
    id = "PR", baseRefOid = first, baseRefName = "main", viewerDidAuthor = false, reviews = { nodes = {} },
    body = "", createdAt = "2026-12-16T11:00:00Z", author = { login = "octocat" },
    comments = { pageInfo = { hasNextPage = false }, nodes = {} },
    summaries = { pageInfo = { hasNextPage = false }, nodes = {} },
    reviewThreads = { pageInfo = { hasNextPage = after ~= nil, endCursor = after }, nodes = threads },
  }, fields or {}) } }
end

local function found(...)
  local nodes = vim.tbl_map(function(number)
    return { number = number, title = "Pull " .. number, state = "OPEN", headRefOid = "f00",
      commits = { totalCount = 1, nodes = { { commit = { oid = head } } } } }
  end, { ... })
  return { q1 = { nodes = nodes } }
end

local function fetch(number)
  commentary.fetch(number)
  wait(function() return not forge.is_running() and not refresh.is_running() end)
  sync()
end

local function by_id(id)
  for _, item in ipairs(state.get_comments()) do
    if item.id == id then return item end
  end
end

local function sign_lines()
  local lines = vim.tbl_map(function(sign) return sign.lnum end,
    vim.fn.sign_getplaced(vim.api.nvim_get_current_buf(), { group = "CommentarySigns" })[1].signs)
  table.sort(lines)
  return lines
end

local function said(text)
  return vim.iter(messages):any(function(message) return message:find(text, 1, true) ~= nil end)
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    vim.o.swapfile = false
    messages = {}
    vim.notify = function(message) table.insert(messages, message) end
    directory = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/forge"
    project = directory .. "/project"
    vim.fn.mkdir(project, "p")
    vim.fn.mkdir(directory .. "/bin", "p")
    vim.fn.writefile({
      "#!/bin/sh",
      "cd '" .. directory .. "/answers' || exit 1",
      "n=$(($(cat count 2>/dev/null || echo 0) + 1)); echo $n > count",
      "cat > $n.question",
      "while [ ! -f $n ]; do n=$((n - 1)); [ $n -gt 0 ] || exit 1; done",
      "cat $n",
    }, directory .. "/bin/gh")
    vim.uv.fs_chmod(directory .. "/bin/gh", 493)
    vim.env.PATH = directory .. "/bin:" .. original.path
    git("init", "-q", "-b", "main")
    first = commit({ "one", "two", "three" }, "Start")
    git("remote", "add", "origin", "git@github.com:o/r.git")
    git("update-ref", "refs/remotes/origin/main", first)
    git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
    head = commit({ "one", "new", "two", "three" }, "Add a line")
    vim.fn.chdir(project)
    state._reset()
    commentary.setup({ comment = { storage = { backend = "file" } } })
    vim.cmd("edit " .. project .. "/file.txt")
    sync()
  end,
  post_case = function()
    wait(function() return not forge.is_running() and not refresh.is_running() end)
    vim.notify, vim.ui.select, vim.env.PATH = original.notify, original.select, original.path
    require("commentary.ui").show_comment_input = original.input
    vim.cmd("silent! %bwipeout!")
    state._reset()
    vim.fn.chdir(original.cwd)
    vim.fn.delete(directory, "rf")
  end,
} })

T["repositories are recognized in the addresses of remotes"] = function()
  local expected = { owner = "o", name = "r.x" }
  for _, url in ipairs({ "https://github.com/o/r.x.git", "https://token@github.com/o/r.x/", "git@github.com:o/r.x.git",
    "ssh://git@github.com/o/r.x.git", "ssh://git@ssh.github.com:443/o/r.x.git", "github.com:o/r.x" }) do
    eq({ url, github.repository(url) }, { url, expected })
  end
  for _, url in ipairs({ "https://notgithub.com/o/r", "https://example.com/github.com/r", "/srv/github.com/o/r", "../r" }) do
    eq({ url, github.repository(url) }, { url, nil })
  end
end

T["times are read as UTC"] = function()
  eq(github._parse_time("1970-01-01T00:00:00Z"), 0)
  eq(github._parse_time("2024-02-29T23:59:59Z"), 1709251199)
  eq(github._parse_time("2026-12-16T11:31:00Z"), 1797420660)
end

T["pull requests are given as a number or an address"] = function()
  eq(forge.parse_number("12"), 12)
  eq(forge.parse_number("#12"), 12)
  eq(forge.parse_number("https://github.com/o/r/pull/12/files#diff"), 12)
  eq(forge.parse_number("12; rm"), nil)
  commentary.fetch("nonsense")
  eq(said("Not the number"), true)
end

T["the pull request of the checked out commit is shown"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?\r\nReally"), comment("C2", "Because", {
    createdAt = "2026-12-16T11:32:00Z", author = vim.NIL }) }) }))
  fetch()
  match(questions()[1].variables.q1, "^repo:o/r is:pr " .. head .. "$")
  eq(questions()[2].variables, { owner = "o", name = "r", number = 7, first = true })
  local root, reply = by_id("C1"), by_id("C2")
  eq({ root.comment, root.author, root.source, root.line_start, root.anchor_status, root.parent_id },
    { "Why?\nReally", "octocat", "GitHub", 3, "attached", nil })
  eq({ reply.author, reply.parent_id, reply.thread_id }, { "ghost", "C1", "T1" })
  eq(sign_lines(), { 3 })
  eq(said("GitHub #7: Add a line\n1 open thread"), true)
  -- Nothing of it is among the comments of the user.
  eq(state.get_local_comments(), {})
  eq(vim.fn.glob(project .. "/.commentary/*.md"), "")
end

T["threads follow the code, and leave with the commit"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "zero" })
  eq(state.get_comments()[1].line_start, 4)
  vim.cmd("silent write")
  git("commit", "-qam", "Local work on top")
  sync()
  eq(state.get_comments()[1].line_start, 4)
  git("checkout", "-q", "--detach", "origin/main")
  vim.cmd("silent edit!")
  sync()
  eq({ state.get_comments(), sign_lines() }, { {}, {} })
  git("checkout", "-q", head)
  vim.cmd("silent edit!")
  sync()
  eq(sign_lines(), { 3 })
end

T["a comment on a commit that is not here is placed by the text of the diff"] = function()
  answer(found(7), pull({
    thread("T1", nil, { comment("C1", "Outdated", { originalCommit = { oid = ("a"):rep(40) },
      diffHunk = "@@ -8,2 +8,3 @@\n one\n-gone\n+new\n two" }) }, { isOutdated = true, originalLine = 10 }),
    thread("T2", nil, { comment("C2", "Lost", { originalCommit = { oid = ("a"):rep(40) },
      diffHunk = "@@ -8,2 +8,3 @@\n+nowhere" }) }, { isOutdated = true, originalLine = 20 }),
  }))
  fetch()
  eq({ by_id("C1").line_start, by_id("C1").anchor_status }, { 3, "attached" })
  eq(by_id("C2").anchor_status, "detached")
  eq(sign_lines(), { 3 })
end

T["ranges of lines are used, except from threads that are on one line"] = function()
  local hunk = { diffHunk = "@@ -1,3 +1,4 @@\n one\n+new\n two" }
  answer(found(7), pull({
    thread("T1", 3, { comment("C1", "Range", hunk) }, { startLine = 2, originalStartLine = 2 }),
    thread("T2", 1, { comment("C2", "One", hunk) }, { isOutdated = true, startLine = 9, originalLine = 3 }),
  }))
  fetch()
  eq({ by_id("C1").line_start, by_id("C1").line_end, by_id("C1").context_lines }, { 2, 3, { "new", "two" } })
  eq({ by_id("C2").line_start, by_id("C2").line_end }, { 3, 3 })
end

T["comments on the old side, and resolved ones, are only in the list"] = function()
  answer(found(7), pull({
    thread("T1", 2, { comment("C1", "Old", { diffHunk = "@@ -1,3 +1,2 @@\n one\n-two" }) }, { diffSide = "LEFT" }),
    thread("T2", 3, { comment("C2", "Done") }, { isResolved = true }),
    thread("T3", nil, { comment("C3", "Whole file") }, { subjectType = "FILE", originalLine = nil }),
  }))
  fetch()
  eq(sign_lines(), {})
  eq({ by_id("C3").scope, by_id("C3").anchor_status }, { "file", "attached" })
  eq(#state.get_file_comments(project .. "/file.txt"), 1)
  eq(#state.get_comments_at_location(project .. "/file.txt", 3), 0)
  local entries = {}
  for _, item in ipairs(list._sort_thread_list(require("commentary.thread").build_thread_tree(state.get_comments()), "file")) do
    entries[item.data.root_comment.id] = list._format_telescope_thread_entry(item)
  end
  match(entries.C1, "%[GitHub, old side%] Old")
  match(entries.C2, "file.txt:3: %[GitHub, resolved%] Done")
  match(entries.C3, "%[GitHub%] Whole file")
end

T["remote comments cannot be changed, but answered here"] = function()
  local ui = require("commentary.ui")
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  vim.ui.select = function() error("asked") end
  ui.show_comment_input = function() error("opened") end
  commentary.edit_comment(by_id("C1"))
  commentary.delete_comment(by_id("C1"))
  eq(said("This comment is on GitHub"), true)
  eq({ state.update_comment("C1", { comment = "x" }) }, { false, "remote" })
  eq({ state.delete_comment("C1") }, { false, "remote" })
  list._delete_threads({ { id = "T1", data = { root_comment = by_id("C1"), replies = {} } } })
  eq(said("cannot be deleted here"), true)

  ui.show_comment_input = function(callback) callback("My note") end
  commentary.reply_to_comment(by_id("C1"))
  sync()
  commentary.reply_to_comment(by_id("C1"))
  sync()
  local thread_comments = state.get_thread_comments("T1", project)
  eq(vim.tbl_map(function(item) return item.comment end, thread_comments), { "Why?", "My note", "My note" })
  eq(#vim.fn.glob(project .. "/.commentary/*.md", false, true), 1)
  -- Local answers can be edited, and deleting one leaves the remote comments.
  local note = thread_comments[2]
  eq({ note.source, note.parent_id, note.line_start }, { nil, "C1", 3 })
  eq(state.update_comment(note.id, { comment = "Better" }, project, note), true)
  vim.ui.select = function(_, _, callback) callback("Yes") end
  commentary.delete_comment(by_id(note.id))
  sync()
  eq(#state.get_comments(), 1)
end

T["local answers stay when the remote thread is gone"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  state.add_reply("C1", "My note", project)
  vim.fn.delete(project .. "/.commentary/remote", "rf")
  sync()
  local comments = state.get_comments()
  eq(#comments, 1)
  eq({ comments[1].comment, comments[1].line_start, comments[1].anchor_status }, { "My note", 3, "attached" })
end

T["all pages are read, and later fetches tell what is new"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "One") }) }, nil, "page2"),
    pull({ thread("T2", 1, { comment("C2", "Two", { diffHunk = "@@ -1 +1 @@\n one" }) }) }))
  fetch()
  eq(#state.get_comments(), 2)
  eq(questions()[3].variables.after, "page2")
  answer(pull({ thread("T1", 3, { comment("C1", "One"), comment("C3", "Three"),
    comment("C4", "Mine", { viewerDidAuthor = true }) }) }))
  fetch()
  eq(#questions(), 1)
  eq(#state.get_comments(), 3)
  eq(said("1 open thread, 1 new comment"), true)
end

T["with several pull requests the user chooses, and that is remembered"] = function()
  answer(found(7, 8), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  local offered
  vim.ui.select = function(items, options, callback)
    offered = vim.tbl_map(options.format_item, items)
    callback(items[1])
  end
  commentary.fetch()
  wait(function() return state.get_pull(project) ~= nil end)
  eq(offered, { "#7 Pull 7 (open)", "#8 Pull 8 (open)" })
end

T["a pull request can be shown at another commit"] = function()
  git("checkout", "-q", "--detach", "origin/main")
  vim.cmd("silent edit!")
  answer(pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch("https://github.com/o/r/pull/7")
  eq(by_id("C1").line_start, 2)
end

T["problems are told"] = function()
  answer({ q1 = { nodes = {} } })
  fetch()
  eq(said("No pull request on GitHub has the checked out commit"), true)
  answer({ errors = { { message = "Rate limited" } } })
  fetch(7)
  eq(said("GitHub: Rate limited"), true)
  git("remote", "set-url", "origin", "/srv/project")
  fetch(7)
  eq(said("No remote of this repository is on GitHub"), true)
  eq(state.get_comments(), {})
end

T["a pull request that is shown is fetched again after a while"] = function()
  local config = require("commentary.config")
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  local count = #questions()
  sync()
  eq({ forge.is_running(), #questions() }, { false, count })
  answer(pull({ thread("T1", 3, { comment("C1", "Why?"), comment("C2", "Hello?") }) }))
  config.get_all().forge.refresh_seconds = 0
  sync()
  config.get_all().forge.refresh_seconds = 300
  wait(function() return #state.get_comments() == 2 end)
  eq(said("1 new comment"), true)
end

T["what was fetched is in the comment storage, and Git ignores it"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  local storage = project .. "/.commentary"
  eq(vim.fn.readdir(storage), { "remote" })
  eq(vim.fn.readdir(storage .. "/remote"), { ".gitignore", "github-o-r-7.jsonl" })
  eq(git("status", "--porcelain"), "")
  -- Each worktree has its own.
  local providers = require("commentary.forge.providers")
  local tree = directory .. "/tree"
  git("worktree", "add", "-q", "--detach", tree, head)
  eq(providers.select(tree, require("commentary.workspace").remote_directory(tree)), nil)
  eq(providers.select(tree, storage .. "/remote").number, 7)
end

T["each provider chooses among its own, and the nearest is shown"] = function()
  answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
  fetch()
  local providers, cache = require("commentary.forge.providers"), require("commentary.forge.cache")
  local remote = project .. "/.commentary/remote"
  cache.save(remote, "team", { forge = "Board", number = 1, title = "Not about commits", threads = {} })
  eq(providers.select(project, remote).forge, "GitHub")
  local distance, offered = 1, nil
  table.insert(providers.list, { name = "Board", select = function(_, headers)
    offered = vim.tbl_map(function(header) return header.forge end, headers)
    return headers[1], distance
  end })
  local far = providers.select(project, remote).forge
  git("commit", "-q", "--allow-empty", "-m", "Local")
  distance = 0
  local near = providers.select(project, remote).forge
  table.remove(providers.list)
  eq({ offered, far, near }, { { "Board" }, "GitHub", "Board" })
end

T["comments of a pull request work with one storage for all projects, and with memory storage"] = function()
  for _, storage in ipairs({ { backend = "file", file = { dir = directory .. "/reviews" } }, { backend = "memory" } }) do
    state._reset()
    commentary.setup({ comment = { storage = storage } })
    answer(found(7), pull({ thread("T1", 3, { comment("C1", "Why?") }) }))
    fetch()
    eq(by_id("C1").line_start, 3)
  end
  eq(#vim.fn.readdir(directory .. "/reviews/remote"), 2)
end

local function general(id, body, time, fields)
  return vim.tbl_extend("force", { id = id, body = body, createdAt = "2026-12-16T" .. time .. ":00Z", url = "u",
    isMinimized = false, viewerDidAuthor = false, author = { login = "octocat", __typename = "User" } }, fields or {})
end

local function nodes(items, after)
  return { pageInfo = { hasNextPage = after ~= nil, endCursor = after }, nodes = items }
end

local bot = { login = "github-actions", __typename = "Bot" }

--- A pull request with a discussion.
local function discussed(extra)
  return pull({ thread("T1", 2, { comment("C1", "Why?") }) }, {
    body = "<!-- template -->\n## What it does", author = { login = "ann" },
    comments = nodes(vim.list_extend({
      general("G1", "<!-- marker -->\n### Review by an agent\n\nOne\n\nTwo", "12:00", { author = bot }),
      general("G2", "Short", "12:30", { author = bot }),
    }, extra or {})),
    summaries = nodes({
      general("R1", "Nice", "10:00", { state = "APPROVED", submittedAt = "2026-12-16T13:00:00Z" }),
      general("R2", "", "14:00", { state = "COMMENTED" }),
      general("R3", "", "14:30", { state = "CHANGES_REQUESTED" }),
    }),
  })
end

local function page()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

local function text()
  return table.concat(page(), "\n")
end

local function press(key)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "xt", false)
end

local function key(action)
  press((require("commentary.config").get("keymaps." .. action).key:gsub("<leader>", vim.g.mapleader or "\\")))
end

T["the Overview tells where the pull request stands"] = function()
  answer(discussed())
  fetch(7)
  eq(said("1 open thread, 5 general comments"), true)
  commentary.overview()
  local shown = text()
  match(shown, "^#7 Add a line\nOpen · ann into main · GitHub as of [^\n]+\nChanges requested by octocat\n\nTopics\n")
  match(shown, "\n  Discussion of #7 %[GitHub%]\n    octocat, [^\n]+ · 5 comments · Requested changes\n")
  match(shown, "\nOn the code\n  file.txt:3 %[GitHub%]\n    octocat, [^\n]+ · Why%?$")
  -- Nothing of it is the user's, so nothing waits for them.
  eq(shown:find("●", 1, true), nil)
  eq(vim.bo.modifiable, false)
  press("<CR>")
  match(text(), "^# Add a line %(#7%)")
  press("q")
  eq(text(), shown)
  press("]r<CR>")
  vim.cmd("close") -- The thread, over its code
  eq({ vim.api.nvim_buf_get_name(0), vim.api.nvim_win_get_cursor(0)[1] }, { project .. "/file.txt", 3 })
end

T["the discussion is a topic with folded bots"] = function()
  answer(discussed())
  fetch(7)
  local threads = list._sort_thread_list(require("commentary.thread").build_thread_tree(state.get_comments()))
  local topic = threads[2]
  match(list._format_telescope_thread_entry(topic), "^Discussion of #7: %[5%] %[GitHub%] octocat: Requested changes$")
  eq(sign_lines(), { 3 })
  list._open_thread(topic.data)
  local shown = text()
  match(shown, "^# Add a line %(#7%)\n\n<https://github.com/o/r/pull/7>\n\nann, [^\n]+\n\n## What it does\n")
  match(shown, "\n▸ %*%*github%-actions %(bot%)%*%* %- [^\n]+: Review by an agent\n")
  match(shown, "\n### github%-actions %(bot%) %- [^\n]+\n\nShort\n.*\n%*%*Approved%*%*\n\nNice\n.*\n%*%*Requested changes%*%*$")
  eq(shown:find("Two", 1, true), nil)
  match(vim.api.nvim_get_current_line(), "^### octocat")

  -- A folded comment opens, and stays open when the page changes.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  press("]r")
  match(vim.api.nvim_get_current_line(), "^▸")
  press("<Tab>")
  match(vim.api.nvim_get_current_line(), "^### ▾ github%-actions")
  match(text(), "\nTwo\n")
  press("]r]r")
  local line = vim.api.nvim_get_current_line()
  match(line, "^### octocat")
  answer(discussed({ general("G0", "Early\nremark", "11:30") }))
  fetch(7)
  eq(said("1 new comment"), true)
  match(text(), "\nremark\n")
  match(text(), "\nTwo\n")
  eq(vim.api.nvim_get_current_line(), line)
  press("[r[rza")
  eq(text():find("Two", 1, true), nil)
  press("q")
  eq(vim.api.nvim_buf_get_name(0), project .. "/file.txt")
end

T["an answer to the discussion stays here"] = function()
  answer(discussed())
  fetch(7)
  commentary.overview()
  press("<CR>")
  require("commentary.ui").show_comment_input = function(callback) callback("My answer") end
  key("reply_comment")
  match(text(), "\n### " .. vim.pesc(vim.fn.expand("$USER")) .. " %(not on GitHub%) %- [^\n]+\n\nMy answer$")
  local own = vim.tbl_filter(function(item) return not item.source end, state.get_comments())[1]
  match(require("commentary.forge").unsendable(own), "cannot be sent yet")
  match(table.concat(vim.fn.readfile(vim.fn.glob(project .. "/.commentary/*.md")), "\n"), "^%-%-%-\nscope: topic\ntime: ")
  -- With that, the discussion is the user's too, and an answer by someone else waits for them.
  press("q")
  eq(text():find("●", 1, true), nil)
  answer(discussed({ general("G5", "And now?", "20:00", { createdAt = "2099-01-01T00:00:00Z" }) }))
  fetch(7)
  match(text(), "\nTopics · 1 waits for you\n● Discussion of #7 %[GitHub%]\n    octocat, [^\n]+ · 7 comments · And now%?\n")
end

T["long discussions are fetched in parts"] = function()
  local data = discussed()
  data.repository.pullRequest.comments.pageInfo = { hasNextPage = true, endCursor = "next" }
  answer(data, { repository = { pullRequest = { comments = nodes({ general("G9", "Last", "20:00") }), summaries = nodes({}) } } })
  fetch(7)
  eq(questions()[2].variables.comments, "next")
  local general_comments = vim.tbl_filter(function(item) return item.scope == "topic" end, state.get_comments())
  eq({ #general_comments, general_comments[6].comment }, { 6, "Last" })
end

return T
