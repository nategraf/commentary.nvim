local M = {}

local formatter = require("commentary.formatter")

local function enable_wrapping(previewer)
  local winid = previewer.state and previewer.state.winid
  if not winid or not vim.api.nvim_win_is_valid(winid) then
    return
  end

  vim.wo[winid].wrap = true
  vim.wo[winid].linebreak = true
  vim.wo[winid].breakindent = true
end

--- Where the latest comment starts in previews that show it, and which line was put at
--- the top for that, by buffer
local latest = {} ---@type table<integer, { win: integer, first: integer, top: integer? }>

--- The first line to show so that the end of a buffer is visible from a line on. If
--- that does not fit in the window, it is that line.
---@param win integer
---@param first integer
---@return integer
local function top_line(win, first)
  local height = vim.api.nvim_win_get_height(win) - vim.fn.getwininfo(win)[1].winbar
  local function fits(line)
    return vim.api.nvim_win_text_height(win, { start_row = line - 1, max_height = height + 1 }).all <= height
  end
  if not fits(first) then return first end
  while first > 1 and fits(first - 1) do
    first = first - 1
  end
  return first
end

M.top_line = top_line

--- Scroll a preview to its latest comment, unless the user scrolled it since.
local function scroll_to_latest(buf)
  local view = latest[buf]
  if not view or not vim.api.nvim_win_is_valid(view.win) or vim.api.nvim_win_get_buf(view.win) ~= buf then
    return
  end
  vim.api.nvim_win_call(view.win, function()
    if view.top and vim.fn.winsaveview().topline ~= view.top then
      latest[buf] = nil
      return
    end
    -- With an offset, the cursor would not stay at the top.
    vim.wo[view.win].scrolloff = 0
    view.top = top_line(view.win, math.min(view.first, vim.api.nvim_buf_line_count(buf)))
    vim.fn.winrestview({ lnum = view.top, col = 0, topline = view.top, skipcol = 0 })
  end)
end

--- Show the latest comment of a thread, now and when md-mode.nvim has rendered it, as
--- that changes how many rows the text takes.
---@param previewer table
---@param first integer Line that the comment starts at
local function follow_latest(previewer, first)
  local buf, win = previewer.state.bufnr, previewer.state.winid
  if not win then return end
  for other in pairs(latest) do
    if not vim.api.nvim_buf_is_valid(other) then latest[other] = nil end
  end
  latest[buf] = { win = win, first = first }
  vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("CommentaryPreviewLatest", { clear = true }),
    pattern = "MdModeDraw",
    callback = function(args) scroll_to_latest(args.data.buf) end,
  })
  scroll_to_latest(buf)
  -- Telescope puts a new buffer in the window only after this.
  vim.schedule(function() scroll_to_latest(buf) end)
end

--- Fill a preview with Markdown. The name lets md-mode.nvim render it.
local function show(previewer, lines)
  local buf = previewer.state.bufnr
  enable_wrapping(previewer)
  if vim.api.nvim_buf_get_name(buf) == "" then
    vim.api.nvim_buf_set_name(buf, "commentary://picker/" .. buf)
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = false
end

--- Format a thread for picker previews.
---@param thread_info table Thread list entry
---@return string[] lines
---@return integer latest Line that the latest comment starts at
function M.format_thread(thread_info)
  local root = thread_info.data.root_comment
  local comments = { root }
  vim.list_extend(comments, thread_info.data.replies or {})

  local lines, owners = formatter.format_view(comments)
  local first = #lines
  while first > 1 and owners[first - 1] == owners[#lines] do
    first = first - 1
  end
  -- After the separator, which counts to the comment below it
  return lines, first > 1 and first + 3 or 1
end

--- Create a custom previewer for Telescope that shows comment content
function M.telescope_comment_previewer()
  local previewers = require("telescope.previewers")

  return previewers.new_buffer_previewer({
    title = "Comment Details",
    get_buffer_by_name = function(_, entry)
      return (entry.value.root or "") .. (entry.value.id or tostring(entry.value))
    end,
    define_preview = function(self, entry)
      show(self, formatter.format_view({ entry.value }))
    end,
  })
end

--- Create a Telescope previewer for an entire comment thread, scrolled to the latest comment.
function M.telescope_thread_previewer()
  local previewers = require("telescope.previewers")

  return previewers.new_buffer_previewer({
    title = "Thread Details",
    get_buffer_by_name = function(_, entry)
      return entry.value.id or tostring(entry.value)
    end,
    define_preview = function(self, entry)
      local lines, first = M.format_thread(entry.value)
      show(self, lines)
      follow_latest(self, first)
    end,
  })
end

M._enable_wrapping = enable_wrapping

return M
