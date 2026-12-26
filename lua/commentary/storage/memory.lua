local M = {}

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
  return vim.deepcopy(session.comments)
end

--- Get a specific comment by ID
---@param id string
---@return table|nil
function M.get(id)
  for _, comment in ipairs(session.comments) do
    if comment.id == id then
      return vim.deepcopy(comment)
    end
  end
  return nil
end

--- Update a comment
---@param id string Comment ID
---@param updates table Fields to update
---@return boolean success
function M.update(id, updates)
  for index, comment in ipairs(session.comments) do
    if comment.id == id then
      local updated_comment = vim.tbl_extend("force", comment, updates)
      updated_comment.id = comment.id
      updated_comment.timestamp = comment.timestamp
      session.comments[index] = updated_comment
      return true
    end
  end
  return false
end

--- Delete a comment by ID
---@param id string
---@return boolean success
function M.delete(id)
  local target
  for _, comment in ipairs(session.comments) do
    if comment.id == id then
      target = comment
      break
    end
  end
  if not target then
    return false
  end

  local removed = require("commentary.thread").get_comment_and_followups(target, session.comments)
  local removed_ids = {}
  for _, comment in ipairs(removed) do
    removed_ids[comment.id] = true
  end

  session.comments = vim.tbl_filter(function(comment)
    return not removed_ids[comment.id]
  end, session.comments)
  return true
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
    if comment.file == file and line >= comment.line_start and line <= comment.line_end then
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
