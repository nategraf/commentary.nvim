--- Changes to one thread, for any storage.
---
--- Each function here returns an edit: a function from the comments of a thread,
--- as they are in storage at that moment, to the comments it should have. An edit
--- that no longer applies returns nil and a reason instead:
---   "missing"  the comment or thread was deleted
---   "changed"  it is not what the user saw; the current comment follows, if known
local M = {}

---@alias CommentaryEdit fun(thread: table[]): table[]?, string?, table?

local function same_origin(a, b)
  return a.author == b.author and a.timestamp == b.timestamp
end

local function same_text(a, b)
  return vim.trim(a.comment or "") == vim.trim(b.comment or "")
end

--- Find a comment that the user saw. In review files from older versions the IDs
--- of replies are positions, so an ID can belong to another comment by now.
---@param thread table[]
---@param id string
---@param seen table? The comment as the user saw it; without it, trust the ID
---@return integer? index
---@return string? reason
---@return table? current
function M.locate(thread, id, seen)
  local by_id, exact, origin = nil, {}, {}
  for index, comment in ipairs(thread) do
    if comment.id == id then
      by_id = index
    end
    if seen and same_origin(comment, seen) then
      table.insert(origin, index)
      if same_text(comment, seen) then
        table.insert(exact, index)
      end
    end
  end
  if not seen then
    return by_id, not by_id and "missing" or nil
  end
  if vim.list_contains(exact, by_id) then
    return by_id
  elseif #exact == 1 then
    return exact[1]
  end
  local current = vim.list_contains(origin, by_id) and by_id or #origin == 1 and origin[1] or nil
  if current then
    return nil, "changed", thread[current]
  end
  return nil, "missing"
end

--- Add a comment at the end.
---@param comment table
---@return CommentaryEdit
function M.append(comment)
  return function(thread)
    local result = vim.list_extend({}, thread)
    table.insert(result, comment)
    return result
  end
end

--- Change fields of a comment. The location of a thread belongs to its first
--- comment, and is given to the others as well.
---@param id string
---@param updates table
---@param seen table?
---@return CommentaryEdit
function M.update(id, updates, seen)
  return function(thread)
    local index, reason, current = M.locate(thread, id, seen)
    if not index then
      return nil, reason, current
    end
    local shared = {}
    if index == 1 then
      for _, field in ipairs({ "scope", "file", "line_start", "line_end", "context_lines", "anchor" }) do
        shared[field] = updates[field]
      end
    end
    local result = {}
    for position, comment in ipairs(thread) do
      local changed = vim.tbl_extend("force", comment, position == index and updates or shared)
      changed.id, changed.timestamp = comment.id, comment.timestamp
      result[position] = changed
    end
    return result
  end
end

--- Delete a comment and those after it. Threads are linear, so later comments
--- answer earlier ones.
---@param id string
---@param seen table[]? Comments the user agreed to delete, starting with this one
---@return CommentaryEdit
function M.delete(id, seen)
  return function(thread)
    local index, reason, current = M.locate(thread, id, seen and seen[1])
    if not index then
      return nil, reason, current
    end
    for position = index, seen and #thread or 0 do
      local known = vim.iter(seen):any(function(comment)
        return same_origin(comment, thread[position]) and same_text(comment, thread[position])
      end)
      if not known then
        return nil, "changed", thread[position]
      end
    end
    return vim.list_slice(thread, 1, index - 1)
  end
end

--- Change the text of some comments and delete others, all or nothing.
---@param revisions { seen: table, text: string? }[] Without text, delete the comment
---@return CommentaryEdit
function M.revise(revisions)
  return function(thread)
    local result, deleted = vim.list_extend({}, thread), {}
    for _, revision in ipairs(revisions) do
      local index, reason, current = M.locate(thread, revision.seen.id, revision.seen)
      if not index then
        return nil, reason, current
      elseif revision.text then
        result[index] = vim.tbl_extend("force", thread[index], { comment = revision.text })
      else
        deleted[index] = true
      end
    end
    local kept = {}
    for index, comment in ipairs(result) do
      if not deleted[index] then
        table.insert(kept, comment)
      end
    end
    if deleted[1] and #kept > 0 then
      return nil, "replies"
    end
    return kept
  end
end

--- Take a comment out of its thread, because a forge has it now. The others stay, and
--- if it was the first one, they answer the thread on the forge.
---@param seen table The comment as it was sent
---@param reply_to string? ID of that thread
---@return CommentaryEdit
function M.hand_over(seen, reply_to)
  return function(thread)
    local index, reason, current = M.locate(thread, seen.id, seen)
    if not index then
      return nil, reason, current
    end
    local result = vim.list_extend({}, thread)
    local sent = table.remove(result, index)
    if index == 1 and result[1] then
      local first = vim.tbl_extend("force", result[1], { frontmatter = sent.frontmatter })
      first.metadata = vim.tbl_extend("force", first.metadata or {}, {
        reply_to = reply_to or (sent.metadata or {}).reply_to,
      })
      first.metadata.id = nil
      first.parent_id = nil
      result[1] = first
      for position = 2, #result do
        result[position] = vim.tbl_extend("force", result[position], { parent_id = first.id })
      end
    end
    return result
  end
end

--- What to tell the user about a change that was not made.
---@param reason string?
---@return string
function M.explain(reason)
  return ({
    missing = "it was deleted in the meantime",
    changed = "it changed in the meantime",
    replies = "it has replies; delete those first",
    remote = "it belongs to the pull request; change it there",
    locked = "another program is using the review files; try again",
  })[reason] or "the review file could not be written"
end

return M
