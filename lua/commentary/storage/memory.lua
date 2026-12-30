local M = {}

local edits = require("commentary.storage.edits")
local utils = require("commentary.utils")

-- In-memory storage implementation
local session = {
  active = false,
  comments = {},
  start_time = nil,
}

--- Initialize storage
function M.init()
  session.active = true
  session.comments = session.comments or {}
  session.start_time = session.start_time or os.time()
end

--- Check if storage is active
---@return boolean
function M.is_active()
  return session.active
end

--- Add a comment
---@param comment_data table
---@return string id
function M.add(comment_data)
  if not session.active then
    error("Storage not active")
  end

  -- Add metadata
  if not comment_data.id then
    -- The count keeps IDs unique within the session, however fast comments are added
    session.count = (session.count or 0) + 1
    local ms = vim.fn.reltimefloat(vim.fn.reltime()) * 1000
    comment_data.id = string.format("%d_%03d_%d", vim.fn.localtime(), ms % 1000, session.count)
  end
  comment_data.timestamp = comment_data.timestamp or os.time()
  if not comment_data.parent_id then comment_data.thread_id = comment_data.id .. "_thread" end

  table.insert(session.comments, comment_data)
  return comment_data.id
end

--- Get all comments
---@return table[]
function M.get_all()
  return utils.with_titles(vim.deepcopy(session.comments))
end

--- Get a specific comment by ID
---@param id string
---@return table|nil
function M.get(id)
  for _, comment in ipairs(M.get_all()) do
    if comment.id == id then return comment end
  end
  return nil
end

--- The comments of a thread
---@param id string ID of any comment in it
---@return table[] thread
function M.thread(id)
  local comment = M.get(id)
  if not comment then
    return {}
  elseif not comment.thread_id then
    return { comment }
  end
  return vim.tbl_filter(function(other) return other.thread_id == comment.thread_id end, M.get_all())
end

--- Change a thread
---@param id string ID of any comment in it
---@param edit CommentaryEdit
---@return table[]? thread
---@return string? reason
---@return table? current
function M.change(id, edit)
  local before = M.thread(id)
  if #before == 0 then
    return nil, "missing"
  end
  local after, reason, current = edit(before)
  if not after then
    return nil, reason, current
  end
  local old, new = {}, {}
  for _, comment in ipairs(before) do old[comment.id] = true end
  for _, comment in ipairs(after) do new[comment.id] = comment end
  local comments = {}
  for _, comment in ipairs(session.comments) do
    if not old[comment.id] then
      table.insert(comments, comment)
    elseif new[comment.id] then
      table.insert(comments, new[comment.id])
      new[comment.id] = nil
    end
  end
  for _, comment in ipairs(after) do
    if new[comment.id] then table.insert(comments, comment) end
  end
  session.comments = comments
  return after
end

--- Update a comment
---@param id string Comment ID
---@param updates table Fields to update
---@param seen table? The comment that the user edited
---@return boolean success
---@return string? reason
---@return table? current
function M.update(id, updates, seen)
  local thread, reason, current = M.change(id, edits.update(id, updates, seen))
  return thread ~= nil, reason, current
end

--- Delete a comment and the replies after it
---@param id string
---@param seen table[]? Comments that the user agreed to delete
---@return boolean success
---@return string? reason
function M.delete(id, seen)
  local thread, reason = M.change(id, edits.delete(id, seen))
  return thread ~= nil, reason
end

--- Clear all comments
function M.clear()
  session.comments = {}
end

--- Get comments for a specific file and line range
---@param file string
---@param line number
---@return table[]
function M.get_at_location(file, line)
  local results = {}
  for _, comment in ipairs(session.comments) do
    if comment.file == file and comment.line_start and line >= comment.line_start and line <= comment.line_end then
      table.insert(results, vim.deepcopy(comment))
    end
  end
  return results
end

--- Reset internal state (for testing purposes)
---@private
function M._reset()
  session.active = false
  session.comments = {}
  session.start_time = nil
end

return M
