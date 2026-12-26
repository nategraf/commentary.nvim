--- The comments of every project in use. Each project keeps its comments in its
--- own storage (see commentary.workspace); this module combines them for reading
--- and sends each change to the project that it is for.
---
--- Comments returned from here carry the `root` of their project, which is not
--- part of what is stored. Their `file` starts from it, and their IDs are only
--- unique within it, so functions that take an ID also take a root. Without one
--- they use the first project that has the ID.
local M = {}

local workspace = require("commentary.workspace")

local workspaces = {} ---@type CommentaryWorkspace[] the current directory's first
local initialized = false
-- Locations are looked up by a background worker instead of on each read.
local background = false
local watching = false
local refresh_callbacks = {}
local recover_history = false

local function comment_fingerprint(comment)
  return vim.json.encode({
    file = comment.file,
    line_start = comment.line_start,
    line_end = comment.line_end,
    author = comment.author,
    timestamp = comment.timestamp,
    comment = comment.comment,
    thread_id = comment.thread_id,
    parent_id = comment.parent_id,
    anchor = comment.anchor,
  })
end

local function comment_identity(comment, index)
  if comment.id then
    return tostring(comment.id)
  end

  return string.format(
    "%s\0%s\0%s\0%s\0%d",
    comment.file or "",
    comment.author or "",
    comment.timestamp or "",
    comment.comment or "",
    index
  )
end

local function index_comments(comments)
  local indexed = {}
  for index, comment in ipairs(comments) do
    indexed[comment_identity(comment, index)] = {
      comment = vim.deepcopy(comment),
      fingerprint = comment_fingerprint(comment),
    }
  end
  return indexed
end

local function no_changes()
  return { added = {}, removed = {}, updated = {} }
end

--- Mark comments from a storage with the project they belong to.
local function with_root(space, comments)
  return vim.tbl_map(function(comment)
    return vim.tbl_extend("force", comment, { root = space.root })
  end, comments)
end

local function stored_comments(space)
  return with_root(space, space.storage.get_all())
end

--- Collect a list from each workspace into one.
---@param root string? Only this project
---@param get fun(space: CommentaryWorkspace): table[]
local function collect(root, get)
  local result = {}
  for _, space in ipairs(workspaces) do
    if not root or space.root == root then
      vim.list_extend(result, get(space))
    end
  end
  return result
end

local function loaded_workspace(root)
  for _, space in ipairs(workspaces) do
    if space.root == root then
      return space
    end
  end
end

local function open_workspace(root)
  local space = workspace.open(root)
  space.snapshot = background and {} or nil
  return space
end

--- The workspace of a project, to change its comments. The project may have no
--- open file, for example when a comment moves there.
---@param root string
---@return CommentaryWorkspace
local function workspace_for_change(root)
  local space = loaded_workspace(root)
  if not space then
    space = open_workspace(root)
    table.insert(workspaces, space)
  end
  -- Tell comments that were already there from the ones the change adds.
  space.known = space.known or index_comments(stored_comments(space))
  return space
end

--- Follow the current directory and the open files.
local function update_workspaces()
  local current = {}
  for _, root in ipairs(workspace.roots()) do
    table.insert(current, loaded_workspace(root) or open_workspace(root))
  end
  local closed = vim.tbl_filter(function(space) return not vim.list_contains(current, space) end, workspaces)
  workspaces = current
  if #closed > 0 and background then
    M.refresh_ui()
  end
end

--- Find what changed in a workspace since the last time.
local function reconcile_comments(space, comments)
  local current = index_comments(comments)
  local previous = space.known or {}
  local changes = no_changes()

  for id, entry in pairs(current) do
    local old_entry = previous[id]
    if not old_entry then
      table.insert(changes.added, entry.comment)
    elseif old_entry.fingerprint ~= entry.fingerprint then
      table.insert(changes.updated, {
        before = old_entry.comment,
        after = entry.comment,
      })
    end
  end

  for id, entry in pairs(previous) do
    if not current[id] then
      table.insert(changes.removed, entry.comment)
    end
  end

  space.known = current
  return changes
end

local function add_changes(changes, more)
  for kind, list in pairs(changes) do
    vim.list_extend(list, more[kind])
  end
end

local function sort_changes(changes)
  local function by_location(a, b)
    local a_comment = a.after or a
    local b_comment = b.after or b
    for _, field in ipairs({ "root", "file" }) do
      if (a_comment[field] or "") ~= (b_comment[field] or "") then
        return (a_comment[field] or "") < (b_comment[field] or "")
      end
    end
    if (a_comment.line_start or 0) ~= (b_comment.line_start or 0) then
      return (a_comment.line_start or 0) < (b_comment.line_start or 0)
    end
    return (a_comment.timestamp or 0) < (b_comment.timestamp or 0)
  end

  table.sort(changes.added, by_location)
  table.sort(changes.removed, by_location)
  table.sort(changes.updated, by_location)
end

local function emit_changes(changes, source)
  if #changes.added == 0 and #changes.removed == 0 and #changes.updated == 0 then
    return
  end

  vim.api.nvim_exec_autocmds("User", {
    pattern = "CommentaryCommentsChanged",
    modeline = false,
    data = vim.tbl_extend("force", { source = source }, changes),
  })
end

--- Editor writes are durable before this point. Reconcile their text and
--- identities immediately; location work can finish in the background.
local function update_snapshot(space)
  local positions = {}
  for _, comment in ipairs(space.snapshot) do positions[comment.id] = comment end
  space.snapshot = vim.tbl_map(function(comment)
    local old = positions[comment.id]
    if old and vim.deep_equal(old.anchor, comment.anchor) then
      for _, field in ipairs({ "file", "line_start", "line_end", "anchor_status", "anchor_reason", "anchor_resolved", "anchor_bufnr" }) do
        comment[field] = old[field]
      end
    else
      comment.anchor_status, comment.anchor_reason, comment.anchor_resolved = "detached", "pending", false
    end
    return comment
  end, vim.deepcopy(stored_comments(space)))
end

---@param changed CommentaryWorkspace[]
---@param source string
---@param reported_changes table? Report these instead of the observed changes
local function finish_change(changed, source, reported_changes)
  local observed_changes = no_changes()
  for _, space in ipairs(changed) do
    add_changes(observed_changes, reconcile_comments(space, stored_comments(space)))
    if background then
      update_snapshot(space)
    end
  end
  sort_changes(observed_changes)
  local changes = reported_changes or observed_changes
  if background then
    M.request_sync()
  end
  M.refresh_ui()
  emit_changes(changes, source)
  return changes
end

local function assert_initialized()
  assert(initialized, "State not initialized. Call require('commentary').setup() first.")
end

--- Find a stored comment.
---@param id string
---@param root string?
---@return CommentaryWorkspace? space
---@return table? comment As stored, without its root
local function find_comment(id, root)
  assert_initialized()
  for _, space in ipairs(root and { loaded_workspace(root) or open_workspace(root) } or workspaces) do
    local comment = space.storage.get(id)
    if comment then
      return space, comment
    end
  end
end

--- Read the threads again from storage.
---@param root string?
---@return table threads By commentary.thread's key()
local function reload_threads(root)
  assert_initialized()
  return require("commentary.thread").build_thread_tree(collect(root, function(space)
    if space.storage.reload then
      space.storage.reload()
    end
    return stored_comments(space)
  end))
end

--- Find a thread by its ID.
local function find_thread(threads, thread_id, root)
  for _, space in ipairs(workspaces) do
    local data = threads[require("commentary.thread").key({ root = space.root, thread_id = thread_id })]
    if data and (not root or space.root == root) then
      return data
    end
  end
end

--- Open the storage of the projects in use.
---@param in_background boolean? Look up the comments with request_sync() and watch their storage
function M.init(in_background)
  if initialized then
    return
  end

  background = in_background == true
  watching = background and require("commentary.config").get("comment.storage.backend") == "file"
  update_workspaces()
  if not background then
    for _, space in ipairs(workspaces) do
      space.known = index_comments(stored_comments(space))
    end
  end
  initialized = true
end

--- Check if review session is active
---@return boolean
function M.is_active()
  return M.get_storage().is_active()
end

--- Refresh UI elements (markers, etc.) after state changes
function M.refresh_ui(comments)
  -- Update visual indicators (signs and virtual text)
  require("commentary.comment").update_indicators(comments)

  -- Future: Update other UI elements like statusline, floating windows, etc.
end

--- Sync state from storage and report loaded changes.
---@param source string? Change source; defaults to "storage"
---@return table changes
function M.sync_from_storage(source)
  assert_initialized()
  require("commentary.anchor").invalidate_cache()
  for _, space in ipairs(workspaces) do
    -- Explicitly reload storage if it has reload method
    if space.storage.reload then
      space.storage.reload()
    end
  end

  return finish_change(workspaces, source or "storage")
end

--- Nonblocking refresh for editor events. Keep the last complete snapshot
--- visible and reject obsolete work after writes, edits, or project changes.
---@param callback fun()? Called once the comments are up to date
---@param options { recover: boolean? }? Search the Git history for missing provenance
function M.request_sync(callback, options)
  assert_initialized()
  if callback then table.insert(refresh_callbacks, callback) end
  recover_history = recover_history or (options or {}).recover == true
  background = true
  update_workspaces()

  local requested, requests, directories = {}, {}, {}
  for _, space in ipairs(workspaces) do
    space.snapshot = space.snapshot or {}
    requested[space.root] = space
    local directory = space.storage.directory
    table.insert(directories, directory)
    table.insert(requests, {
      root = space.root,
      directory = directory,
      comments = not directory and space.storage.get_all() or nil,
      evidence = space.evidence,
    })
  end
  if watching then
    require("commentary.watch").set(directories, function() M.request_sync() end)
  end

  require("commentary.refresh").request(requests, function(result)
    local changes = no_changes()
    for _, data in ipairs(result.workspaces) do
      local space = requested[data.root]
      if space and space == loaded_workspace(data.root) then
        if space.storage.accept_snapshot then space.storage.accept_snapshot(data.comments) end
        local comments = with_root(space, data.comments)
        if space.known then
          add_changes(changes, reconcile_comments(space, comments))
        else
          space.known = index_comments(comments)
        end
        space.evidence = data.evidence
        space.snapshot = data.resolved
      end
    end
    recover_history = false
    local snapshot = collect(nil, function(space) return space.snapshot end)
    require("commentary.anchor").apply_snapshot(snapshot)
    M.refresh_ui(snapshot)
    sort_changes(changes)
    emit_changes(changes, "storage")
    local callbacks = refresh_callbacks
    refresh_callbacks = {}
    for _, done in ipairs(callbacks) do done() end
  end, { recover = recover_history, on_error = function() refresh_callbacks = {} end })
end

--- Clear the comments of one project, or of all in use
---@param root string?
function M.clear(root)
  assert_initialized()
  local cleared = {}
  for _, space in ipairs(root and { workspace_for_change(root) } or workspaces) do
    space.storage.clear()
    table.insert(cleared, space)
  end
  require("commentary.anchor").clear()
  finish_change(cleared, "editor")
  vim.notify("All comments cleared")
end

--- Add a comment to the project of its file
---@param comment_data table Comment data. Without a `root`, its `file` is absolute
--- or starts from the project of the current directory.
function M.add_comment(comment_data)
  assert_initialized()
  local root = comment_data.root
  if not root then
    local path = require("commentary.anchor").absolute_file(comment_data.file)
    root = workspace.root_for(path)
    if root ~= M.project_root() then
      comment_data.file = require("commentary.utils").normalize_path(path, root)
    end
  end
  comment_data.root = nil
  local space = workspace_for_change(root)

  -- Prepare metadata for root comments
  if not comment_data.parent_id then
    comment_data.author = comment_data.author or vim.fn.expand("$USER")
    comment_data.replies = {}
  end

  -- Storage assigns the root ID and thread ID together, before publishing.
  local id = space.storage.add(comment_data)

  finish_change({ space }, "editor")
  return id
end

--- Get all comments, with their current locations
---@param root string? Only those of this project
---@return table[]
function M.get_comments(root)
  assert_initialized()
  local anchor = require("commentary.anchor")
  if background then
    return anchor.current_positions(collect(root, function(space) return space.snapshot end))
  end
  return anchor.resolve_all(collect(root, stored_comments))
end

--- Get a specific comment by ID
---@param id string Comment ID
---@param root string?
---@return table?
function M.get_comment(id, root)
  local space, comment = find_comment(id, root)
  return space and vim.tbl_extend("force", comment, { root = space.root }) or nil
end

--- Get every thread as it is in storage now, with its stored location
---@return table threads By commentary.thread's key()
function M.get_stored_threads()
  return reload_threads()
end

--- Reattach a complete thread, preserving its comments and identities. A thread
--- attached to a file of another project moves to the storage of that project.
---@param thread_id string
---@param context table Destination, as from utils.get_selection_context()
---@param expected table? Do nothing when the root comment is no longer like this
---@param root string? Project that has the thread now
function M.reattach_thread(thread_id, context, expected, root)
  local data = find_thread(reload_threads(root), thread_id, root)
  if not data then
    return false
  end
  if expected then
    for _, field in ipairs({ "id", "file", "line_start", "line_end", "anchor" }) do
      if not vim.deep_equal(data.root_comment[field], expected[field]) then return false end
    end
  end
  local destination = context.root or workspace.root_for(vim.api.nvim_buf_get_name(context.bufnr))
  local captured = require("commentary.anchor").capture(vim.tbl_extend("force", context, { root = destination }))
  local updates = {
    file = captured.path,
    line_start = context.line_start,
    line_end = context.line_end,
    context_lines = context.lines,
    anchor = captured,
  }
  local space = workspace_for_change(data.root_comment.root)
  local changed = { space }
  if destination ~= space.root then
    local comments = { data.root_comment }
    vim.list_extend(comments, data.replies)
    local target = workspace_for_change(destination)
    -- Remove the thread only after it is saved in its new place.
    target.storage.adopt(vim.tbl_map(function(comment)
      return vim.tbl_extend("force", comment, updates)
    end, comments))
    table.insert(changed, target)
    if not space.storage.delete(data.root_comment.id) then
      vim.notify("The thread was copied, but could not be removed from " .. space.root, vim.log.levels.WARN)
    end
  else
    -- File storage keeps the location in shared thread frontmatter. Memory
    -- storage keeps one copy per comment, so update replies there as well.
    if not space.storage.update(data.root_comment.id, updates) then
      return false
    end
    if space.storage == require("commentary.storage.memory") then
      for _, reply in ipairs(data.replies) do
        space.storage.update(reply.id, updates)
      end
    end
  end
  require("commentary.anchor").clear()
  finish_change(changed, "editor")
  return true
end

--- Update a comment
---@param id string Comment ID
---@param updates table Fields to update
---@param root string?
---@return boolean success
function M.update_comment(id, updates, root)
  local space, comment = find_comment(id, root)
  if not space then
    return false
  end
  space = workspace_for_change(space.root)

  -- Merge updates
  local updated_comment = vim.tbl_extend("force", comment, updates)
  -- Preserve id and timestamp
  updated_comment.id = comment.id
  updated_comment.timestamp = comment.timestamp

  if not space.storage.update(id, updated_comment) then
    return false
  end
  finish_change({ space }, "editor")
  return true
end

--- Delete a comment
---@param id string Comment ID
---@param root string?
---@return boolean success
function M.delete_comment(id, root)
  local space, comment = find_comment(id, root)
  if not space then
    return false
  end
  space = workspace_for_change(space.root)
  local removed_comments = with_root(
    space,
    require("commentary.thread").get_comment_and_followups(comment, space.storage.get_all())
  )
  local success = space.storage.delete(id)
  if success then
    -- Legacy thread files derive reply IDs from their position. Report the
    -- logical cascade rather than storage-level identity changes caused by a
    -- rewrite.
    finish_change({ space }, "editor", { added = {}, removed = removed_comments, updated = {} })
  end
  return success
end

--- Delete complete threads with one UI refresh and change event per batch.
---@param targets (string|{ id: string, root: string? })[] Thread IDs
function M.delete_threads(targets)
  local threads = reload_threads()
  local result = { threads = 0, comments = 0, failures = {} }
  local seen, removed, changed = {}, {}, {}
  for _, target in ipairs(targets) do
    local id = type(target) == "table" and target.id or target
    local data = find_thread(threads, id, type(target) == "table" and target.root or nil)
    if not data then
      table.insert(result.failures, id .. ": thread no longer exists")
    elseif not seen[data] then
      seen[data] = true
      local space = workspace_for_change(data.root_comment.root)
      if not vim.list_contains(changed, space) then
        table.insert(changed, space)
      end
      -- Both backends delete the entire thread when given its root ID.
      local ok, deleted = pcall(space.storage.delete, data.root_comment.id)
      if ok and deleted then
        result.threads = result.threads + 1
        table.insert(removed, data.root_comment)
        vim.list_extend(removed, data.replies)
      else
        table.insert(result.failures, id .. ": " .. (ok and "deletion failed" or tostring(deleted)))
      end
    end
  end
  result.comments = #removed
  if #changed > 0 then
    finish_change(changed, "editor", { added = {}, updated = {}, removed = removed })
  end
  return result
end

--- Replace all comments of a project (used for preview editing)
---@param new_comments table[] New comments array
---@param root string? Defaults to the project of the current directory
function M.replace_comments(new_comments, root)
  assert_initialized()
  local space = workspace_for_change(root or M.project_root())

  require("commentary.anchor").clear()

  -- Clear existing comments
  space.storage.clear()

  -- Add all new comments
  for _, comment in ipairs(new_comments) do
    space.storage.add(comment)
  end

  finish_change({ space }, "editor")
end

--- Get session metadata
---@return table
function M.get_metadata()
  assert_initialized()
  return {
    start_time = os.time(), -- For file storage, we don't track session start time
    comment_count = #collect(nil, stored_comments),
  }
end

--- Get comments at specific location
---@param file string Absolute path, or a path from the project of the current directory
---@param line number
---@param last integer? Last line, when the location covers more than one
---@return table[]
function M.get_comments_at_location(file, line, last)
  last = last or line
  local results = {}
  local anchor = require("commentary.anchor")
  local path = anchor.absolute_file(file)
  for _, comment in ipairs(M.get_comments()) do
    if anchor.is_attached(comment) and last >= comment.line_start and line <= comment.line_end
      and anchor.absolute_file(comment.file, comment.root) == path then
      table.insert(results, comment)
    end
  end
  return results
end

--- Add a reply to a comment
---@param parent_id string Parent comment ID (can be any comment in the thread)
---@param reply_text string Reply text
---@param root string?
---@return string|nil reply_id
function M.add_reply(parent_id, reply_text, root)
  local space, parent = find_comment(parent_id, root)
  if not space then
    vim.notify("Parent comment not found", vim.log.levels.ERROR)
    return nil
  end
  space = workspace_for_change(space.root)

  -- Always create a reply to the thread, not nested under specific comment
  local id = space.storage.add(require("commentary.thread").create_reply(parent, reply_text))

  finish_change({ space }, "editor")
  return id
end

--- Get all comments in a thread
---@param thread_id string Thread ID
---@param root string?
---@return table[] comments
function M.get_thread_comments(thread_id, root)
  return require("commentary.thread").get_thread_comments(thread_id, M.get_comments(root), root)
end

--- Get the storage of the project in the current directory (for internal use)
---@return table storage
function M.get_storage()
  assert_initialized()
  return workspaces[1].storage
end

--- The project whose comments are used when there is no file to go by
---@return string root
function M.project_root()
  assert_initialized()
  return workspaces[1].root
end

--- Reset internal state (for testing purposes)
---@private
function M._reset()
  require("commentary.watch").stop()
  require("commentary.refresh").cancel()
  require("commentary.anchor").clear()
  require("commentary.comment").clear_indicators()
  workspaces = {}
  initialized = false
  background = false
  watching = false
  refresh_callbacks = {}
  recover_history = false
end

return M
