-- Neovim runs in one repository, and commented files are in others.
local anchor = require("commentary.anchor")
local commentary = require("commentary")
local state = require("commentary.state")
local thread = require("commentary.thread")
local eq = MiniTest.expect.equality
local original_cwd, original_select, original_notify = vim.fn.getcwd(), vim.ui.select, vim.notify
local directory, project, inner, outside

local function git(cwd, ...)
  local result = vim.system({ "git", "-C", cwd, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... }):wait()
  assert(result.code == 0, result.stderr)
end

local function repository(path)
  vim.fn.mkdir(path, "p")
  vim.fn.writefile({ "one", "two", "three" }, path .. "/file.txt")
  git(path, "init", "-q")
  git(path, "add", "file.txt")
  git(path, "commit", "-q", "-m", "Start")
  return path
end

--- Comments are loaded and located in the background.
local function sync()
  local done = false
  state.request_sync(function() done = true end)
  assert(vim.wait(10000, function() return done end, 10), "the background lookup did not finish")
end

local function setup(dir)
  state._reset()
  commentary.setup({ comment = { storage = { backend = "file", file = { dir = dir or ".commentary" } } } })
  sync()
end

--- Comment on a line of the current buffer, as :CommentaryComment does.
local function comment_on(line, text, id)
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  local context = require("commentary.utils").get_selection_context(0)
  return state.add_comment({
    id = id, file = context.file, root = context.root, line_start = line, line_end = line, comment = text,
    context_lines = context.lines, anchor = anchor.capture(context),
  })
end

local function stored(root)
  local names = vim.fn.glob(root .. "/.commentary/*.md", false, true)
  return vim.tbl_map(function(name) return vim.fs.basename(name) end, names)
end

local function read(root, id)
  return table.concat(vim.fn.readfile(root .. "/.commentary/" .. id .. ".md"), "\n")
end

local function texts(comments)
  local result = vim.tbl_map(function(comment) return comment.comment end, comments)
  table.sort(result)
  return result
end

local function sign_lines()
  local signs = vim.fn.sign_getplaced(vim.api.nvim_get_current_buf(), { group = "CommentarySigns" })[1].signs
  return vim.tbl_map(function(sign) return sign.lnum end, signs)
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    vim.o.swapfile = false
    vim.notify = function() end
    directory = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/workspaces"
    project = repository(directory .. "/project")
    inner = repository(directory .. "/project/inner")
    outside = repository(directory .. "/outside")
    vim.fn.chdir(project)
    setup()
  end,
  post_case = function()
    vim.ui.select, vim.notify = original_select, original_notify
    vim.cmd("silent! %bwipeout!")
    vim.fn.chdir(original_cwd)
    state._reset()
    vim.fn.delete(directory, "rf")
  end,
} })

for _, name in ipairs({ "inside", "outside" }) do
  T["a file in a repository " .. name .. " the project has its comments in that repository"] = function()
    local root = name == "inside" and inner or outside
    vim.cmd("edit " .. root .. "/file.txt")
    local id = comment_on(2, "Two")
    eq({ #stored(root), #stored(project) }, { 1, 0 })
    MiniTest.expect.match(read(root, id), "\nfile: file.txt\n")
    MiniTest.expect.no_equality(read(root, id):find("base_commit", 1, true), nil)
    eq(read(root, id):find(directory, 1, true), nil)
    sync()

    local comment = state.get_comments()[1]
    eq({ comment.root, comment.file, comment.anchor_status }, { root, "file.txt", "attached" })
    eq(sign_lines(), { 2 })
    eq(#state.get_comments_at_location(root .. "/file.txt", 2), 1)

    -- Found again by its text after the file changed.
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "zero" })
    vim.cmd("silent write")
    anchor.clear()
    sync()
    eq(state.get_comments()[1].line_start, 3)

    -- The same comments show wherever Neovim is.
    vim.fn.chdir(root)
    sync()
    eq({ texts(state.get_comments()), sign_lines() }, { { "Two" }, { 3 } })
    vim.fn.chdir(directory)
    sync()
    eq({ texts(state.get_comments()), sign_lines() }, { { "Two" }, { 3 } })
  end
end

T["comments cover the current directory and the open files"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(1, "Outside")
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(1, "Project")
  sync()
  eq(texts(state.get_comments()), { "Outside", "Project" })
  eq(state.get_comments()[1].comment, "Project")
  eq(texts(state.get_comments(outside)), { "Outside" })

  vim.cmd("bwipeout " .. outside .. "/file.txt")
  sync()
  eq(texts(state.get_comments()), { "Project" })
  vim.cmd("bwipeout " .. project .. "/file.txt")
  sync()
  eq(texts(state.get_comments()), { "Project" })
end

T["loading the comments of another repository is not reported as new comments"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(1, "Old")
  vim.cmd("bwipeout")
  sync()
  local events = {}
  local autocmd = vim.api.nvim_create_autocmd("User", {
    pattern = "CommentaryCommentsChanged", callback = function(args) table.insert(events, args.data) end,
  })
  vim.cmd("edit " .. outside .. "/file.txt")
  sync()
  eq({ texts(state.get_comments()), #events }, { { "Old" }, 0 })
  comment_on(2, "New")
  vim.api.nvim_del_autocmd(autocmd)
  eq(#events, 1)
  eq({ texts(events[1].added), events[1].source }, { { "New" }, "editor" })
end

T["threads with the same ID in two repositories stay apart"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(1, "Outside", "same")
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(3, "Project", "same")
  sync()
  eq(vim.tbl_count(thread.build_thread_tree(state.get_comments())), 2)
  eq(sign_lines(), { 3 })
  eq({ state.get_comments(outside)[1].line_start, state.get_comments(project)[1].line_start }, { 1, 3 })

  state.add_reply("same", "Reply", outside)
  eq(texts(state.get_thread_comments("same_thread", outside)), { "Outside", "Reply" })
  eq(texts(state.get_thread_comments("same_thread", project)), { "Project" })
  eq(state.update_comment("same", { comment = "Edited" }, outside), true)
  eq({ state.get_comment("same", outside).comment, state.get_comment("same", project).comment }, { "Edited", "Project" })

  -- The view of a thread acts on the thread that it shows.
  local ui = require("commentary.ui")
  ui.show_comment_list(state.get_thread_comments("same_thread", outside))
  eq(ui.comment_under_cursor().root, outside)
  vim.cmd("close")

  local result = state.delete_threads({ { id = "same_thread", root = outside } })
  eq({ result.threads, result.comments }, { 1, 2 })
  eq({ #stored(outside), #stored(project) }, { 0, 1 })
end

T["lists name the repository of comments from elsewhere"] = function()
  vim.cmd("edit " .. inner .. "/file.txt")
  comment_on(1, "Inner")
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(1, "Outside")
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(1, "Project")
  sync()
  local list = require("commentary.list")
  local entries = list._sort_thread_list(thread.build_thread_tree(state.get_comments()), "file")
  local labels = vim.tbl_map(list._format_telescope_thread_entry, entries)
  table.sort(labels)
  local expected = {
    vim.fn.fnamemodify(outside, ":~") .. "/file.txt:1: Outside", "file.txt:1: Project", "inner/file.txt:1: Inner",
  }
  table.sort(expected)
  eq(labels, expected)

  for _, entry in ipairs(entries) do
    -- Telescope uses the ID as a file name.
    eq(vim.fn.fnamemodify(entry.id, ":t"), entry.data.id)
    eq(list._jump_to_comment(entry.data.root_comment), true)
    eq(vim.api.nvim_buf_get_name(0), entry.data.root_comment.root .. "/file.txt")
  end
end

T["changes made outside Neovim are noticed in every repository"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  local id = comment_on(1, "Outside")
  sync()
  local path = outside .. "/.commentary/" .. id .. ".md"
  local content = read(outside, id):gsub("Outside", "Changed")
  vim.fn.writefile(vim.split(content, "\n"), path)
  assert(vim.wait(5000, function() return state.get_comments()[1].comment == "Changed" end, 10))
end

T["clearing and previewing act on the repository of the current file"] = function()
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(1, "Project")
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(1, "Outside")
  sync()

  commentary.preview()
  local buf = vim.api.nvim_get_current_buf()
  local content = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  MiniTest.expect.match(content, "Outside")
  eq(content:find("Project", 1, true), nil)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split((content:gsub("Outside", "Edited")), "\n"))
  vim.cmd("write | close")
  sync()
  eq({ texts(state.get_comments(outside)), texts(state.get_comments(project)) }, { { "Edited" }, { "Project" } })

  vim.cmd("buffer " .. vim.fn.bufnr(outside .. "/file.txt"))
  local prompt
  vim.ui.select = function(_, opts, callback)
    prompt = opts.prompt
    callback("Yes")
  end
  commentary.clear()
  eq(prompt, "Delete all 1 review comment in " .. vim.fn.fnamemodify(outside, ":~") .. "?")
  eq({ #stored(outside), #stored(project) }, { 0, 1 })
end

T["a thread attached to a file in another repository moves there"] = function()
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(1, "Moving", "same")
  state.add_reply("same", "Reply", project)
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(3, "Already here", "same")
  sync()

  vim.ui.select = function(items, _, callback)
    for _, item in ipairs(items) do
      if item.data.root_comment.comment == "Moving" then callback(item) end
    end
  end
  commentary.reattach_thread(2, 2)
  sync()
  eq({ #stored(project), #stored(outside) }, { 0, 2 })
  eq(state.get_comment("same", outside).comment, "Already here")
  eq(texts(state.get_comments_at_location(outside .. "/file.txt", 2)), { "Moving", "Reply" })
  eq(sign_lines(), { 2, 3 })
end

T["candidates are searched in the repository of the thread"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  local id = comment_on(2, "Two")
  local expected = state.get_comment(id, outside)
  local result = require("commentary.candidate-search").search(expected, outside)
  eq(vim.tbl_map(function(candidate) return candidate.file end, result.candidates), { outside .. "/file.txt" })
  local apply = require("commentary.reattach").apply
  eq(apply(expected.thread_id, expected, result.candidates[1], outside), true)
  eq(#stored(outside), 1)
end

T["the project keeps its comments on files of a repository inside it"] = function()
  -- As saved by versions that stored comments by the current directory.
  local storage = require("commentary.storage.file").open(project .. "/.commentary")
  storage.add({
    id = "old", file = "inner/file.txt", line_start = 2, line_end = 2, comment = "Old", author = "Test",
    context_lines = { "two" }, anchor = { version = 1, path = "inner/file.txt", selected = { "two" } },
  })
  vim.cmd("edit " .. inner .. "/file.txt")
  sync()
  eq(sign_lines(), { 2 })
  local comment = state.get_comments_at_location(inner .. "/file.txt", 2)[1]
  state.add_reply(comment.id, "Reply", comment.root)
  eq({ #stored(project), #stored(inner) }, { 1, 0 })
  MiniTest.expect.match(read(project, "old"), "Reply")
end

T["a file outside any repository uses the project of the current directory"] = function()
  vim.fn.writefile({ "loose" }, directory .. "/loose.txt")
  vim.cmd("edit " .. directory .. "/loose.txt")
  comment_on(1, "Loose")
  sync()
  eq({ #stored(project), sign_lines() }, { 1, { 1 } })
end

T["an absolute storage directory holds the comments of every repository"] = function()
  local shared = directory .. "/shared"
  setup(shared)
  vim.cmd("edit " .. outside .. "/file.txt")
  comment_on(2, "Outside")
  vim.cmd("edit " .. project .. "/file.txt")
  comment_on(1, "Project")
  sync()
  eq(#vim.fn.glob(shared .. "/*.md", false, true), 2)
  eq({ #stored(project), #stored(outside) }, { 0, 0 })
  eq(#state.get_comments(), 2)
  eq(sign_lines(), { 1 })
  vim.cmd("buffer " .. vim.fn.bufnr(outside .. "/file.txt"))
  eq(sign_lines(), { 2 })
end

T["history is recovered in each repository"] = function()
  vim.cmd("edit " .. outside .. "/file.txt")
  vim.api.nvim_buf_set_lines(0, 3, 3, false, { "four" })
  local id = comment_on(4, "Four")
  eq(state.get_comment(id, outside).anchor.base_line_start, nil)
  vim.cmd("silent write")
  git(outside, "commit", "-qam", "Four")
  -- Rewritten and surrounded by new text: only the history can place it.
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "zero", "one", "two", "three", "FOUR" })
  vim.cmd("silent write")
  anchor.clear()
  local done = false
  state.request_sync(function() done = true end, { recover = true })
  assert(vim.wait(10000, function() return done end, 10))
  local comment = state.get_comments()[1]
  eq({ comment.anchor_status, comment.line_start }, { "attached", 5 })
end

return T
