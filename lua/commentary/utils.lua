local M = {}

local function path_contains_symlink(path)
  local current = path
  while current do
    local stat = vim.uv.fs_lstat(current)
    if stat and stat.type == "link" then
      return true
    end

    local parent = vim.fs.dirname(current)
    if not parent or parent == current then
      break
    end
    current = parent
  end
  return false
end

--- Find the root of the Git repository containing a path.
--- Both normal repositories (.git directory) and worktrees (.git file) are
--- supported. Symlinks in the path and symlinked .git markers are ignored.
---@param path string Path from which to search upward
---@return string? root
function M.find_git_root(path)
  local absolute_path = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  local path_stat = vim.uv.fs_lstat(absolute_path)
  local directory = path_stat and path_stat.type == "directory" and absolute_path
    or vim.fs.dirname(absolute_path)

  if not directory or path_contains_symlink(directory) then
    return nil
  end

  local current = directory
  while current do
    local marker_stat = vim.uv.fs_lstat(vim.fs.joinpath(current, ".git"))
    if marker_stat and (marker_stat.type == "directory" or marker_stat.type == "file") then
      return current
    end

    local parent = vim.fs.dirname(current)
    if not parent or parent == current then
      break
    end
    current = parent
  end

  return nil
end

--- The name that comments use for a file: relative to the root of the project
--- that stores them, or absolute for a file outside that project.
---@param path string Path to normalize
---@param root string? Project root; defaults to the project of the current directory
---@return string
function M.normalize_path(path, root)
  local absolute_path = vim.fn.fnamemodify(path, ":p")
  root = vim.fs.normalize(root or M.get_project_root()):gsub("/$", "") .. "/"
  if vim.startswith(absolute_path, root) then
    return absolute_path:sub(#root + 1)
  end
  return absolute_path
end

--- The name to show for the file of a comment. Paths start from the project of
--- the current directory; a file of another project shows where that project is.
---@param comment table
---@return string
function M.display_file(comment)
  if M.is_topic(comment) then
    local elsewhere = comment.root and comment.root ~= M.get_project_root()
    return M.shorten(comment.title or M.topic_title(comment.comment), 60) .. (elsewhere and " (" .. vim.fn.fnamemodify(comment.root, ":~:.") .. ")" or "")
  end
  local file = comment.file or ""
  if not comment.root or file:sub(1, 1) == "/" or comment.root == M.get_project_root() then
    return file
  end
  return vim.fn.fnamemodify(comment.root .. "/" .. file, ":~:.")
end

--- Whether a comment is about its file as a whole. It has no lines then.
---@param comment table
---@return boolean
function M.is_file_comment(comment)
  return comment.scope == "file"
end

--- Cut a text that is too long for one line.
---@param text string
---@param limit integer Characters
---@return string
function M.shorten(text, limit)
  return vim.fn.strchars(text) > limit and vim.trim(vim.fn.strcharpart(text, 0, limit - 1)) .. "…" or text
end

--- The title of a topic: the first line of its first comment.
---@param text string
---@return string title
---@return string rest The text below it
function M.topic_title(text)
  local line, rest = vim.trim(text):match("^([^\n]*)\n?(.*)$")
  local title = vim.trim((line:gsub("^#+%s+", "")))
  return title ~= "" and title or "Topic", vim.trim(rest)
end

--- Give the comments of topics the title of their topic, which is not stored.
---@param comments table[] They are changed
---@return table[] comments
function M.with_titles(comments)
  local titles = {}
  for _, comment in ipairs(comments) do
    if M.is_topic(comment) and not comment.parent_id then
      titles[comment.id] = M.topic_title(comment.comment)
    end
  end
  for _, comment in ipairs(next(titles) and comments or {}) do
    comment.title = titles[comment.parent_id or comment.id]
  end
  return comments
end

--- Whether the user of this editor wrote a comment.
---@param comment table
---@return boolean
function M.is_mine(comment)
  if comment.source then return comment.mine == true end
  return comment.author == nil or comment.author == vim.fn.expand("$USER")
end

--- Whether a comment is about the work as a whole. It has a title in place of a file.
---@param comment table
---@return boolean
function M.is_topic(comment)
  return comment.scope == "topic"
end

--- Whether a comment is about certain lines of a file.
---@param comment table
---@return boolean
function M.has_lines(comment)
  return not M.is_file_comment(comment) and not M.is_topic(comment)
end

--- The lines of a comment, for people.
---@param comment table
---@return string
function M.line_label(comment)
  if not M.has_lines(comment) then
    return M.is_topic(comment) and "topic" or "file"
  end
  if comment.line_start == comment.line_end then
    return tostring(comment.line_start or 0)
  end
  return string.format("%d-%d", comment.line_start or 0, comment.line_end or 0)
end

--- The file and lines of a comment, for people. Without lines if it has none.
---@param comment table
---@return string
function M.location(comment)
  if not M.has_lines(comment) then
    return M.display_file(comment)
  end
  return M.display_file(comment) .. ":" .. M.line_label(comment)
end

--- The first line of a comment that says something, without most of the markup.
---@param text string
---@return string
function M.gist(text)
  for line in text:gsub("<!%-%-.-%-%->", ""):gmatch("[^\n]+") do
    line = line:gsub("!%[[^%]]*%]%([^)]*%)", ""):gsub("%[([^%]]*)%]%([^)]*%)", "%1"):gsub("</?%a[^>]*>", "")
    line = vim.trim((line:gsub("^[%s#>*-]+", ""):gsub("%*%*", "")))
    if line:find("[%w\128-\255]") then return line end
  end
  return vim.trim(text:match("[^\n]*"))
end

--- One line that stands for a thread where the user chooses one.
---@param comments table[]
---@return string
function M.thread_label(comments)
  local first, staged = comments[1], vim.iter(comments):any(M.is_staged)
  for _, comment in ipairs(comments) do
    if not comment.parent_id then first = comment end
  end
  local text = first.comment:match("^[^\n]*")
  if vim.fn.strchars(text) > 50 then
    text = vim.fn.strcharpart(text, 0, 49) .. "…"
  end
  local replies = #comments - 1
  return string.format("%s: %s%s", M.author_label(first), text, replies > 0
    and string.format(" (%d %s%s)", replies, replies == 1 and "reply" or "replies",
      staged and not M.is_staged(first) and ", staged" or "") or "")
end

--- Get visual selection range
--- Based on the context.lua implementation
---@return number start_line
---@return number start_col
---@return number end_line
---@return number end_col
function M.get_visual_range()
  local start_line, start_col = unpack(vim.fn.getpos("v"), 2, 3)
  local end_line, end_col = unpack(vim.fn.getpos("."), 2, 3)

  -- Ensure start is before end
  if start_line > end_line or (start_line == end_line and start_col > end_col) then
    start_line, end_line = end_line, start_line
    start_col, end_col = end_col, start_col
  end

  -- Handle visual line mode
  if end_col == 2147483647 then
    end_col = vim.fn.col({ end_line, "$" }) - 1
  end

  return start_line, start_col, end_line, end_col
end

--- Whether a line has no screen row of its own, because another plugin hides
--- it (conceal_lines). screenpos() reports the next visible row for such a
--- line, not 0.
---@param win integer
---@param line integer 1-based
---@return boolean
function M.is_line_hidden(win, line)
  local height = vim.api.nvim_win_text_height(win, { start_row = line - 1, end_row = line - 1 })
  return height.all - height.fill == 0
end

--- The last line that a cursor on `line` stands for: hidden lines below it
--- belong to the visible line, for example the source of a drawn diagram.
---@param win integer
---@param line integer 1-based
---@return integer
function M.last_line_at(win, line)
  if vim.wo[win].conceallevel == 0 then
    return line
  end
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  while line < count and M.is_line_hidden(win, line + 1) do
    line = line + 1
  end
  return line
end

--- The visible line that stands for a line.
---@param win integer
---@param line integer 1-based
---@return integer
function M.visible_line(win, line)
  if vim.wo[win].conceallevel > 0 then
    while line > 1 and M.is_line_hidden(win, line) do
      line = line - 1
    end
  end
  return line
end

--- Get the current selection context
---@param context_lines number? Number of context lines
---@return table
function M.get_selection_context(context_lines)
  context_lines = context_lines or 0
  local mode = vim.fn.mode()
  local bufnr = vim.api.nvim_get_current_buf()
  local file_path = vim.api.nvim_buf_get_name(bufnr)

  local root = require("commentary.workspace").root_for_buffer(bufnr)
  local context = {
    file = M.normalize_path(file_path, root),
    root = root,
    bufnr = bufnr,
  }

  if mode:match("[vV]") then
    -- Visual mode
    local start_line, start_col, end_line, end_col = M.get_visual_range()
    context.line_start = start_line
    context.line_end = end_line
    context.start_col = math.max(0, start_col - 1)
    context.end_col = end_col
  else
    -- Normal mode
    local row = vim.api.nvim_win_get_cursor(0)[1]
    context.line_start = math.max(1, row - context_lines)
    context.line_end = M.last_line_at(0, row) + context_lines
    context.start_col = 0
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  context.line_end = math.min(line_count, context.line_end)

  -- Get the actual lines
  local lines = vim.api.nvim_buf_get_lines(bufnr, context.line_start - 1, context.line_end, false)
  context.lines = lines
  context.line_count = #lines
  context.end_col = context.end_col or #(lines[#lines] or "")

  local anchor_context = require("commentary.config").get("comment.anchor.context_lines") or 3
  context.before_lines = vim.api.nvim_buf_get_lines(
    bufnr,
    math.max(0, context.line_start - anchor_context - 1),
    context.line_start - 1,
    false
  )
  context.after_lines = vim.api.nvim_buf_get_lines(
    bufnr,
    context.line_end,
    math.min(line_count, context.line_end + anchor_context),
    false
  )

  return context
end

--- Escape special characters for literal matching
---@param str string
---@return string
function M.escape_pattern(str)
  return str:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
end

--- Create a unique file name for saving
---@param format string Deprecated, always uses markdown
---@return string
function M.generate_filename(format)
  local timestamp = os.date("%Y-%m-%d-%H%M%S")
  return string.format("commentary-%s.md", timestamp)
end

--- Copy text to clipboard
---@param text string
---@return boolean success
function M.copy_to_clipboard(text)
  local ok, result = pcall(vim.fn.setreg, "+", text)
  if ok then
    return true
  else
    vim.notify("Failed to copy to clipboard: " .. tostring(result), vim.log.levels.ERROR)
    return false
  end
end

---@param dir string Directory with ~ and variables already expanded
---@return boolean
function M.is_absolute(dir)
  return dir:match("^/") ~= nil or dir:match("^~") ~= nil or dir:match("^%a:[/\\]") ~= nil
end

--- Get the storage directory
---@param dir string Directory path from config
---@param root string? Project root; defaults to the project of the current directory
---@return string directory path
function M.get_storage_dir(dir, root)
  local expanded_dir = vim.fn.expand(dir)
  if M.is_absolute(expanded_dir) then
    return expanded_dir
  end
  return (root or M.get_project_root()) .. "/" .. dir
end

--- Get project root (git root or cwd)
---@return string
function M.get_project_root()
  return M.find_git_root(vim.fn.getcwd()) or vim.fn.getcwd()
end

--- Generate a unique filename for auto-save
---@return string filename
function M.generate_auto_save_filename()
  local timestamp = os.date("%Y-%m-%d-%H%M%S")
  local ms = vim.fn.reltimefloat(vim.fn.reltime()) * 1000
  local seq = string.format("%03d", ms % 1000)
  return string.format("%s-%s.md", timestamp, seq)
end

--- Save text to a file
---@param filepath string
---@param content string
---@return boolean success
function M.save_to_file(filepath, content)
  -- Create directory if it doesn't exist
  local dir = vim.fn.fnamemodify(filepath, ":h")
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end

  -- Write content to file
  local file = io.open(filepath, "w")
  if not file then
    vim.notify("Failed to open file: " .. filepath, vim.log.levels.ERROR)
    return false
  end

  file:write(content)
  file:close()
  return true
end

--- Whether a comment is marked for the next review.
---@param comment table
---@return boolean
function M.is_staged(comment)
  return not comment.source and type(comment.metadata) == "table"
    and (comment.metadata.staged == true or type(comment.metadata.staged) == "string")
end

--- Who wrote a comment, and where if not here.
---@param comment table
---@return string
function M.author_label(comment)
  local author = comment.author or vim.fn.expand("$USER")
  if not comment.source then
    return author .. (M.is_staged(comment) and " (staged)" or "")
  end
  return author .. " on " .. comment.source .. (comment.pending and " (pending)" or "")
end

return M
