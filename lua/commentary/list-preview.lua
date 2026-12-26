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
function M.format_thread(thread_info)
  local root = thread_info.data.root_comment
  local comments = { root }
  vim.list_extend(comments, thread_info.data.replies or {})

  return formatter.format_view(comments)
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

--- Create a Telescope previewer that shows an entire comment thread.
function M.telescope_thread_previewer()
  local previewers = require("telescope.previewers")

  return previewers.new_buffer_previewer({
    title = "Thread Details",
    get_buffer_by_name = function(_, entry)
      return entry.value.id or tostring(entry.value)
    end,
    define_preview = function(self, entry)
      show(self, M.format_thread(entry.value))
    end,
  })
end

M._enable_wrapping = enable_wrapping

return M
