local M = {}

local state = require("commentary.state")
local utils = require("commentary.utils")
local ui = require("commentary.ui")
local anchor = require("commentary.anchor")
local margin = require("commentary.margin")

-- Create namespaces once at module load
local ns_virtual_text = vim.api.nvim_create_namespace("CommentaryVirtualText")
local ns_context = vim.api.nvim_create_namespace("commentary_context")

--- Ask for the text of a new comment, and add it.
---@param data table The comment without its text
---@param context table? For the place of the input window
---@param title string?
---@param on_close fun()?
local function ask(data, context, title, on_close)
  local saved_id
  ui.show_comment_input(function(comment_text)
    if on_close then on_close() end
    if not comment_text or comment_text == "" then
      return false
    end

    if saved_id then
      local ok, reason = state.update_comment(saved_id, { comment = comment_text }, data.root)
      return ok, "The comment was not saved: " .. require("commentary.storage.edits").explain(reason)
    end

    -- Always create a new comment (new thread)
    local comment_data = vim.tbl_extend("force", data, { comment = comment_text })
    saved_id = state.add_comment(comment_data)

    -- Copy to clipboard if enabled
    if require("commentary.config").get("comment.auto_copy_on_add") then
      utils.copy_to_clipboard(require("commentary.formatter").format({ comment_data }))
    end

    vim.notify("Comment added to " .. utils.location(data))
    return saved_id ~= nil
  end, context, title)
end

--- The file in the work tree that a buffer of Fugitive has an older version of, such
--- as the left side of a diff. Other buffers are their own.
---@param bufnr integer
---@return integer? bufnr
local function work_tree_buffer(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if not name:match("^fugitive:") or vim.fn.exists("*FugitiveReal") == 0 then
    return bufnr
  end
  local path = vim.fn.FugitiveReal(name)
  if path == "" or path == name or vim.fn.filereadable(path) == 0 then
    vim.notify("This file is not in the work tree any more, so it cannot be commented on", vim.log.levels.WARN)
    return nil
  end
  local real = vim.fn.bufadd(path)
  vim.fn.bufload(real)
  return real
end

--- The lines of the work tree that a selection is about.
---@param context table From get_selection_context()
---@return table? context Nil if they are not there any more
local function in_work_tree(context)
  local bufnr = work_tree_buffer(context.bufnr)
  if not bufnr or bufnr == context.bufnr then
    return bufnr and context
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local place = anchor._diff_projection({ base_line_start = context.line_start, base_line_end = context.line_end },
    table.concat(vim.api.nvim_buf_get_lines(context.bufnr, 0, -1, false), "\n"), table.concat(lines, "\n"))
  if not place or place.status ~= "attached" then
    vim.notify("These lines changed since this version. Comment on the new version, beside them", vim.log.levels.WARN)
    return nil
  end
  local root = require("commentary.workspace").root_for_buffer(bufnr)
  return vim.tbl_extend("force", context, {
    bufnr = bufnr,
    root = root,
    file = utils.normalize_path(vim.api.nvim_buf_get_name(bufnr), root),
    line_start = place.line_start,
    line_end = place.line_end,
    before_lines = vim.list_slice(lines, math.max(1, place.line_start - #context.before_lines), place.line_start - 1),
    after_lines = vim.list_slice(lines, place.line_end + 1, place.line_end + #context.after_lines),
  })
end

--- Add a comment at the current location
---@param context_lines number? Number of context lines
function M.add(context_lines)
  -- Get the current selection context
  local context = utils.get_selection_context(context_lines)
  local bufnr = context.bufnr
  local target = in_work_tree(context)
  if not target then return end

  -- Highlight the context range (always highlight at least the current line/selection)
  vim.api.nvim_buf_clear_namespace(bufnr, ns_context, 0, -1)
  for line = context.line_start - 1, context.line_end - 1 do
    vim.api.nvim_buf_add_highlight(bufnr, ns_context, "Visual", line, 0, -1)
  end

  ask({
    file = target.file,
    root = target.root,
    line_start = target.line_start,
    line_end = target.line_end,
    context_lines = target.lines,
    anchor = anchor.capture(target),
  }, context, nil, function()
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns_context, 0, -1)
    end
  end)
end

--- Add a comment on the current file as a whole
function M.add_to_file()
  local bufnr = work_tree_buffer(vim.api.nvim_get_current_buf())
  if not bufnr then return end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" or vim.bo[bufnr].buftype ~= "" then
    vim.notify("This buffer is not a file", vim.log.levels.WARN)
    return
  end
  local root = require("commentary.workspace").root_for_buffer(bufnr)
  local file = utils.normalize_path(name, root)
  ask({ scope = "file", file = file, root = root, anchor = anchor.capture_file(bufnr, root) }, nil,
    " Comment on " .. vim.fn.fnamemodify(name, ":t") .. " (C-CR to submit) ")
end

-- Forward declarations
local add_signs
local add_virtual_text

--- Update visual indicators (signs and virtual text)
function M.update_indicators(comments)
  local config = require("commentary.config")
  comments = comments or state.get_comments()

  -- Clear existing indicators
  M.clear_indicators()

  -- Group comments by buffer
  local comments_by_buf = {}
  local buffers = anchor.buffer_map()
  for _, comment in ipairs(comments) do
    if anchor.is_attached(comment) and not comment.settled then
      local bufnr = comment.anchor_bufnr or buffers[anchor.absolute_file(comment.file, comment.root)]
      if bufnr then
        comments_by_buf[bufnr] = comments_by_buf[bufnr] or {}
        table.insert(comments_by_buf[bufnr], comment)
      end
    end
  end

  -- Add indicators for each buffer
  for bufnr, buf_comments in pairs(comments_by_buf) do
    if config.get("ui.signs.enabled") then
      add_signs(bufnr, buf_comments)
    end
    if config.get("ui.virtual_text.enabled") and not margin.enabled() then
      add_virtual_text(bufnr, buf_comments)
    end
  end
  margin.refresh(comments_by_buf)
end

--- Show or hide the end-of-line text of one buffer
---@param bufnr number
---@param comments table[]
---@param visible boolean
---@param win integer? Window to fit the text into
function M.update_virtual_text(bufnr, comments, visible, win)
  vim.api.nvim_buf_clear_namespace(bufnr, ns_virtual_text, 0, -1)
  if visible then
    add_virtual_text(bufnr, comments, win)
  end
end

--- Move signs when a line became hidden or visible since they were placed
---@param bufnr number
---@param comments table[]
---@param win integer
function M.update_signs(bufnr, comments, win)
  if require("commentary.config").get("ui.signs.enabled") then
    add_signs(bufnr, comments, win)
  end
end

--- Clear all indicators
function M.clear_indicators()
  -- Clear signs from all buffers
  -- Using pcall to handle different Neovim versions
  local ok, _ = pcall(vim.fn.sign_unplace, "CommentarySigns", {})
  if not ok then
    -- Fallback: clear signs buffer by buffer
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.fn.sign_unplace, "CommentarySigns", { buffer = buf })
      end
    end
  end

  -- Clear virtual text
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns_virtual_text, 0, -1)
    end
  end
end

--- Add signs to buffer
---@param bufnr number
---@param comments table[]
---@param win integer? Window that shows the buffer
add_signs = function(bufnr, comments, win)
  local config = require("commentary.config").get("ui.signs")

  vim.fn.sign_define("CommentaryComment", {
    text = config.text,
    texthl = config.texthl,
    linehl = config.linehl,
    numhl = config.numhl,
  })

  win = win or vim.fn.bufwinid(bufnr)
  local lines = {}
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  for _, comment in ipairs(comments) do
    -- A comment on the whole file has no line to mark.
    for line = math.max(1, comment.line_start or 1), math.min(comment.line_end or 0, line_count) do
      -- A sign on a hidden line would not show.
      lines[win ~= -1 and utils.visible_line(win, line) or line] = true
    end
  end

  local placed = vim.fn.sign_getplaced(bufnr, { group = "CommentarySigns" })[1].signs
  local current = {}
  for _, sign in ipairs(placed) do
    current[sign.lnum] = true
  end
  if #placed == vim.tbl_count(current) and vim.deep_equal(current, lines) then
    return
  end
  vim.fn.sign_unplace("CommentarySigns", { buffer = bufnr })
  for line in pairs(lines) do
    vim.fn.sign_place(0, "CommentarySigns", "CommentaryComment", bufnr, { lnum = line, priority = 100 })
  end
end

--- Shorten end-of-line text to the space after a line
---@param win integer
---@param line integer
---@param text string
---@param prefix string
---@return string text Empty when not even the prefix fits
local function fit(win, line, text, prefix)
  local bufnr = vim.api.nvim_win_get_buf(win)
  local length = #(vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or "")
  local position = vim.fn.screenpos(win, line, math.max(1, length))
  if position.row == 0 then
    return text -- Out of view; fitted when it scrolls in.
  end
  local info = vim.fn.getwininfo(win)[1]
  -- Neovim leaves one blank column before end-of-line text.
  local room = info.wincol + info.width - 1 - position.endcol - 1
  if vim.fn.strdisplaywidth(text) <= room then
    return text
  end
  local icon = vim.trim(prefix) ~= "" and prefix or ""
  if room < vim.fn.strdisplaywidth(icon) + 6 then
    return vim.fn.strdisplaywidth(icon) <= room and icon or ""
  end
  while vim.fn.strdisplaywidth(text) > room - 1 do
    text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
  end
  return text:gsub("%s+$", "") .. "…"
end

--- Add virtual text to buffer
---@param bufnr number
---@param comments table[]
---@param win integer? Fit the text into this window
add_virtual_text = function(bufnr, comments, win)
  local shown_in = win or vim.fn.bufwinid(bufnr)
  local config = require("commentary.config").get("ui.virtual_text")

  -- Group comments by line and thread for virtual text
  local threads_by_line = {}
  for _, comment in ipairs(comments) do
    -- Only show on first line of range, or of the file
    local line = comment.line_start or 1
    if shown_in ~= -1 and line <= vim.api.nvim_buf_line_count(bufnr) then
      line = utils.visible_line(shown_in, line)
    end
    if not threads_by_line[line] then
      threads_by_line[line] = {}
    end

    -- Group by thread
    local thread_id = require("commentary.thread").key(comment)
    if not threads_by_line[line][thread_id] then
      threads_by_line[line][thread_id] = {}
    end
    table.insert(threads_by_line[line][thread_id], comment)
  end

  -- Add virtual text
  for line, line_threads in pairs(threads_by_line) do
    local thread_count = vim.tbl_count(line_threads)
    local text = ""
    local highlight = config.hl

    if thread_count > 1 then
      -- Multiple threads on same line
      local staged = vim.iter(line_threads):any(function(_, entries) return vim.iter(entries):any(utils.is_staged) end)
      text = config.prefix .. string.format("(%d threads%s)", thread_count, staged and ", staged" or "")
    else
      -- Single thread - find the latest comment
      local _, thread_comments = next(line_threads)
      local latest_comment = thread_comments[#thread_comments]

      if thread_comments[1].timestamp then
        table.sort(thread_comments, function(a, b)
          return (a.timestamp or 0) < (b.timestamp or 0)
        end)
        latest_comment = thread_comments[#thread_comments]
      end

      local first_line = latest_comment.comment:match("^[^\n]*") or latest_comment.comment
      if #first_line > 40 then
        first_line = first_line:sub(1, 37) .. "..."
      end
      if utils.is_file_comment(latest_comment) then
        first_line = "File: " .. first_line
      end
      local staged = vim.iter(thread_comments):any(utils.is_staged)
      text = config.prefix .. first_line .. (staged and " (staged)" or "")
    end

    -- Ensure buffer is loaded and line is valid
    if text ~= "" and vim.api.nvim_buf_is_loaded(bufnr) then
      local line_count = vim.api.nvim_buf_line_count(bufnr)
      if win and line <= line_count then
        text = fit(win, line, text, config.prefix)
      end
      if line <= line_count and text ~= "" then
        pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_virtual_text, line - 1, 0, {
          virt_text = { { text, highlight } },
          virt_text_pos = "eol",
        })
      end
    end
  end
end

return M
