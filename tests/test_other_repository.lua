-- Neovim runs in one repository, and the commented file is in another.
local state = require("commentary.state")
local anchor = require("commentary.anchor")
local directory, original_cwd

local function git(cwd, ...)
  local result = vim.system({ "git", "-C", cwd, "-c", "user.name=Test", "-c", "user.email=test@example.com", ... }):wait()
  assert(result.code == 0, result.stderr)
end

local function repository(path)
  vim.fn.mkdir(path, "p")
  vim.fn.writefile({ "one", "two", "three" }, path .. "/file.txt")
  git(path, "init", "-q")
  git(path, "add", ".")
  git(path, "commit", "-q", "-m", "Start")
end

--- Locations are looked up in the background.
local function sync()
  local done = false
  state.request_sync(function() done = true end)
  assert(vim.wait(10000, function() return done end, 10), "the background lookup did not finish")
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    original_cwd = vim.fn.getcwd()
    directory = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/other-repository"
    repository(directory .. "/project")
    repository(directory .. "/project/inner")
    repository(directory .. "/outside")
    vim.fn.chdir(directory .. "/project")
    state._reset()
    anchor.clear()
    require("commentary").setup({ comment = { storage = { backend = "file", file = { dir = ".commentary" } } } })
    state.init()
  end,
  post_case = function()
    state._reset()
    anchor.clear()
    vim.cmd("silent! %bwipeout!")
    vim.fn.chdir(original_cwd)
    vim.fn.delete(directory, "rf")
  end,
} })

for name, case in pairs({
  ["inside the project"] = { "/project/inner/file.txt", "inner/file.txt" },
  ["outside the project"] = { "/outside/file.txt" },
}) do
  T["a file in a repository " .. name .. " keeps its comments"] = function()
    local path = directory .. case[1]
    local file = case[2] or path
    vim.cmd("edit " .. path)
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    local context = require("commentary.utils").get_selection_context(0)
    state.add_comment({
      file = context.file, line_start = 2, line_end = 2, comment = "Two",
      context_lines = context.lines, anchor = anchor.capture(context),
    })
    sync()

    local comment = state.get_comments()[1]
    MiniTest.expect.equality({ comment.file, comment.anchor_status, comment.anchor_reason }, { file, "attached", "attached" })
    MiniTest.expect.equality(anchor.absolute_file(comment.file), path)
    local signs = vim.fn.sign_getplaced(vim.api.nvim_get_current_buf(), { group = "CommentarySigns" })[1].signs
    MiniTest.expect.equality(vim.tbl_map(function(sign) return sign.lnum end, signs), { 2 })
    MiniTest.expect.equality(#state.get_comments_at_location(require("commentary.utils").normalize_path(path), 2), 1)

    -- Found again by its text after the file changed.
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "zero" })
    vim.cmd("silent write")
    anchor.clear()
    sync()
    MiniTest.expect.equality(state.get_comments()[1].line_start, 3)
  end
end

return T
