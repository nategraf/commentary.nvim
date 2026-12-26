-- What keeps large repositories, files and reviews fast must not change results.
local anchor = require("commentary.anchor")
local config = require("commentary.config")
local state = require("commentary.state")
local same = MiniTest.expect.equality

local repo, cwd, system
local function git(...)
  local result = system({ "git", "-C", repo, "-c", "user.name=T", "-c", "user.email=t@example.com", ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      system = vim.system
      repo = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/large"
      vim.fn.mkdir(repo, "p")
      git("init", "-q")
      local lines = {}
      for i = 1, 50 do lines[i] = "line " .. i end
      vim.fn.writefile(lines, repo .. "/a.lua")
      vim.fn.writefile({ "b" }, repo .. "/b.lua")
      git("add", ".")
      git("commit", "-qm", "First")
      cwd = vim.fn.getcwd()
      vim.fn.chdir(repo)
      anchor.clear()
      anchor.renames({})
      config.setup({ comment = { storage = { backend = "file" } } })
      state._reset()
    end,
    post_case = function()
      vim.system = system
      vim.cmd("silent! %bwipeout!")
      state._reset()
      vim.fn.chdir(cwd)
      config.setup({ comment = { storage = { backend = "memory" } } })
      vim.fn.delete(repo, "rf")
    end,
  },
})

local function comment(id, text, line)
  return { id = id, root = repo, file = "a.lua", line_start = line or 5, line_end = line or 5, comment = "x",
    anchor = { version = 1, path = "a.lua", base_commit = git("rev-parse", "HEAD"), selected = { text } } }
end

--- Count the Git commands that a function runs.
local function count_git(run)
  local commands = {}
  vim.system = function(command, ...)
    if command[1] == "git" then table.insert(commands, command[4]) end
    return system(command, ...)
  end
  run()
  vim.system = system
  return commands
end

local function sync()
  local done
  state.request_sync(function() done = true end)
  assert(vim.wait(10000, function() return done end, 5), "no refresh")
end

T["a file that did not move needs no Git"] = function()
  local comments = { comment("1", "line 5"), comment("2", "line 7") }
  same(count_git(function()
    same(vim.tbl_map(function(c) return c.line_start end, anchor.resolve_all(comments)), { 5, 7 })
  end), {})
end

T["renames are looked up once for each commit, and again after a new commit"] = function()
  local comments = { comment("1", "line 5"), comment("2", "line 7") }
  git("commit", "-q", "--allow-empty", "-m", "Second")
  comments[3] = comment("3", "line 9")
  git("mv", "a.lua", "c.lua")
  git("commit", "-qm", "Rename")
  local function files()
    return vim.tbl_map(function(c) return c.file .. ":" .. c.line_start end, anchor.resolve_all(comments))
  end
  local first = count_git(function() same(files(), { "c.lua:5", "c.lua:7", "c.lua:9" }) end)
  same(first, { "rev-parse", "diff-tree", "diff-tree" })
  same(count_git(function() same(files(), { "c.lua:5", "c.lua:7", "c.lua:9" }) end), { "rev-parse" })
  -- Renamed again, but not committed
  git("mv", "c.lua", "d.lua")
  same(files(), { "d.lua:5", "d.lua:7", "d.lua:9" })
  git("commit", "-qm", "Rename again")
  same(files(), { "d.lua:5", "d.lua:7", "d.lua:9" })
  git("rm", "-q", "d.lua")
  same(anchor.resolve_all(comments)[1].anchor_reason, "missing-file")
end

T["an unknown commit does not hide a rename since the last one"] = function()
  local lost = comment("1", "line 5")
  lost.anchor.base_commit = ("12"):rep(20)
  same(anchor.resolve(lost).line_start, 5)
  git("mv", "a.lua", "c.lua")
  same(anchor.resolve(lost).file, "c.lua")
end

T["candidates are the same as in a plain search"] = function()
  math.randomseed(1)
  local texts = { "", "a", " a", "b", "c  d", "c d" }
  for _ = 1, 200 do
    local lines, selected = {}, {}
    for i = 1, 30 do lines[i] = texts[math.random(#texts)] end
    for i = 1, math.random(3) do selected[i] = texts[math.random(#texts)] end
    for _, normalize in ipairs({ false, true }) do
      local function text(line) return normalize and vim.trim((line:gsub("%s+", " "))) or line end
      local expected = {}
      for start = 1, #lines - #selected + 1 do
        local equal = true
        for i, line in ipairs(selected) do equal = equal and text(line) == text(lines[start + i - 1]) end
        if equal then table.insert(expected, start) end
      end
      same(vim.tbl_map(function(c) return c.line_start end,
        anchor._content_candidates({ selected = selected }, lines, normalize)), expected)
    end
  end
end

T["a comment in a large unsaved buffer follows its text"] = function()
  local lines = {}
  for i = 1, 40000 do lines[i] = "some longer text to fill the buffer " .. i end
  vim.fn.writefile(lines, repo .. "/big.txt")
  vim.cmd("edit big.txt")
  state.init(true)
  local id = state.add_comment({ file = "big.txt", line_start = 9, line_end = 9, comment = "x",
    anchor = { version = 1, path = "big.txt", selected = { lines[9] } } })
  -- No extmark knows about the new lines, only their text.
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "new", "lines" })
  anchor.clear()
  sync()
  local found = state.get_comments()[1]
  same({ found.id, found.line_start, found.anchor_status }, { id, 11, "attached" })
end

T["refreshes load what changed and keep the rest"] = function()
  state.init(true)
  local root = { file = "a.lua", line_start = 3, line_end = 3, anchor = { version = 1, path = "a.lua", selected = { "line 3" } } }
  local first = state.add_comment(vim.tbl_extend("force", root, { comment = "First" }))
  local second = state.add_comment(vim.tbl_extend("force", root, { comment = "Second" }))
  sync()
  local events = {}
  local autocmd = vim.api.nvim_create_autocmd("User", {
    pattern = "CommentaryCommentsChanged", callback = function(event) table.insert(events, event.data) end,
  })
  sync()
  same(#events, 0)
  local path = repo .. "/.commentary/" .. second .. ".md"
  vim.fn.writefile(vim.split((table.concat(vim.fn.readfile(path), "\n"):gsub("Second", "Theirs")), "\n"), path)
  sync()
  same({ #events, #events[1].updated, events[1].updated[1].after.comment }, { 1, 1, "Theirs" })
  local texts = {}
  for _, c in ipairs(state.get_comments()) do texts[c.id] = { c.comment, c.file, c.line_start, c.root } end
  same(texts, { [first] = { "First", "a.lua", 3, repo }, [second] = { "Theirs", "a.lua", 3, repo } })
  vim.fn.delete(path)
  sync()
  same({ #events[2].removed, #state.get_comments() }, { 1, 1 })
  -- The source moves while no review file changes.
  vim.fn.writefile({ "new", unpack(vim.fn.readfile("a.lua")) }, "a.lua")
  sync()
  same(state.get_comments()[1].line_start, 4)
  vim.api.nvim_del_autocmd(autocmd)
end

T["writes keep the loaded comments up to date"] = function()
  state.init()
  local storage = require("commentary.storage.file").open(repo .. "/.commentary")
  local ids = {}
  for i = 1, 3 do ids[i] = state.add_comment({ file = "a.lua", line_start = i, line_end = i, comment = "c" .. i }) end
  local reply = state.add_reply(ids[2], "reply")
  state.update_comment(ids[1], { comment = "changed" })
  state.delete_comment(ids[3])
  state.add_reply(ids[1], "other reply")
  state.delete_comment(reply)
  local kept = vim.deepcopy(storage.get_all())
  storage.reload()
  same(kept, storage.get_all())
  same(#kept, 3)
end

return T
