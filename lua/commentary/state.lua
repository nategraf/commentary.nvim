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
local utils = require("commentary.utils")

local workspaces = {} ---@type CommentaryWorkspace[] the current directory's first
local initialized = false
-- Locations are looked up by a background worker instead of on each read.
local background = false
local watching = false
local refresh_callbacks = {}
local recover_history = false

local function comment_fingerprint(comment)
  return vim.json.encode({
    scope = comment.scope,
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

-- A storage returns the same table for a comment until it changes, so there is no
-- need to look at each one again after every write.
local entries = setmetatable({}, { __mode = "k" }) ---@type table<table, { root: string, comment: table, fingerprint: string }>

---@param space CommentaryWorkspace
---@param comments table[] As returned by its storage
local function index_comments(space, comments)
  local indexed = {}
  for index, comment in ipairs(comments) do
    local entry = entries[comment]
    if not entry or entry.root ~= space.root then
      entry = {
        root = space.root,
        comment = vim.tbl_extend("force", vim.deepcopy(comment), { root = space.root }),
        fingerprint = comment_fingerprint(comment),
      }
      entries[comment] = entry
    end
    indexed[comment_identity(comment, index)] = entry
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

--- The comments of a project with those from its forge. A local answer to a remote
--- comment is a thread of its own in storage, so that it is kept when the remote
--- thread is not there. Here it joins that thread.
---@param space CommentaryWorkspace
---@return table[]
local function combined_snapshot(space)
  if not space.remote then
    return space.snapshot or {}
  end
  local combined = vim.list_extend({}, space.remote.snapshot)
  local remote_roots, joined = {}, {}
  for _, comment in ipairs(combined) do
    if not comment.parent_id then remote_roots[comment.thread_id] = comment end
  end
  for _, comment in ipairs(space.snapshot or {}) do
    local remote_root = not comment.parent_id and comment.metadata and remote_roots[comment.metadata.reply_to]
    if remote_root then joined[comment.thread_id] = remote_root end
  end
  for _, comment in ipairs(space.snapshot or {}) do
    local remote_root = joined[comment.thread_id]
    if remote_root then
      comment = vim.tbl_extend("force", comment, { parent_id = remote_root.id, reply_to = remote_root.thread_id })
      for _, field in ipairs({ "thread_id", "scope", "title", "file", "line_start", "line_end", "context_lines", "anchor",
        "anchor_status", "anchor_reason", "anchor_resolved", "anchor_bufnr", "settled" }) do
        comment[field] = remote_root[field]
      end
    end
    table.insert(combined, comment)
  end
  return combined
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
  space.known = space.known or index_comments(space, space.storage.get_all())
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
---@param comments table[] As returned by its storage
local function reconcile_comments(space, comments)
  local current = index_comments(space, comments)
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
  local positions, sources = {}, {}
  for _, comment in ipairs(space.snapshot) do positions[comment.id] = comment end
  space.snapshot = vim.tbl_map(function(stored)
    local old = positions[stored.id]
    sources[stored.id] = stored
    if old and (space.sources or {})[stored.id] == stored then
      return old
    end
    local comment = vim.tbl_extend("force", vim.deepcopy(stored), { root = space.root })
    if old and vim.deep_equal(old.anchor, comment.anchor) then
      for _, field in ipairs({ "file", "line_start", "line_end", "anchor_status", "anchor_reason", "anchor_resolved", "anchor_bufnr" }) do
        comment[field] = old[field]
      end
    else
      comment.anchor_status, comment.anchor_reason, comment.anchor_resolved = "detached", "pending", false
    end
    return comment
  end, space.storage.get_all())
  space.sources = sources
end

---@param changed CommentaryWorkspace[]
---@param source string
---@param reported_changes table? Report these instead of the observed changes
local function finish_change(changed, source, reported_changes)
  local observed_changes = no_changes()
  for _, space in ipairs(changed) do
    add_changes(observed_changes, reconcile_comments(space, space.storage.get_all()))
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

--- Find a comment from a forge.
---@param id string
---@param root string?
---@return CommentaryWorkspace? space
---@return table? comment
local function find_remote_comment(id, root)
  for _, space in ipairs(workspaces) do
    for _, comment in ipairs((not root or space.root == root) and space.remote and space.remote.comments or {}) do
      if comment.id == id then
        return space, comment
      end
    end
  end
end

local function missing_reason(id, root)
  return find_remote_comment(id, root) and "remote" or "missing"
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
      space.known = index_comments(space, space.storage.get_all())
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

  require("commentary.page").refresh(comments)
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

  local requested, requests, directories, held = {}, {}, {}, {}
  for _, space in ipairs(workspaces) do
    space.snapshot = space.snapshot or {}
    requested[space.root] = space
    local directory = space.storage.directory
    table.insert(directories, directory)
    local threads = space.threads or {}
    local comments = not directory and space.storage.get_all() or nil
    held[space.root] = { threads = threads, comments = comments, remote = space.remote }
    table.insert(requests, {
      root = space.root,
      directory = directory,
      comments = comments,
      versions = vim.tbl_map(function(thread) return thread.version end, threads),
      evidence = space.evidence,
      cache = workspace.remote_directory(space.root),
      remote_version = space.remote and space.remote.version,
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
        local comments = held[data.root].comments
        if data.threads then
          comments, space.threads = {}, {}
          for _, thread in ipairs(data.threads) do
            -- Threads that the worker left out are as they were.
            thread.comments = thread.comments or held[data.root].threads[thread.id].comments
            space.threads[thread.id] = thread
            vim.list_extend(comments, thread.comments)
          end
        end
        if space.storage.accept_snapshot then space.storage.accept_snapshot(comments) end
        if space.known then
          add_changes(changes, reconcile_comments(space, comments))
        else
          space.known = index_comments(space, comments)
        end
        space.sources = {}
        local snapshot = {}
        for index, comment in ipairs(comments) do
          space.sources[comment.id] = comment
          snapshot[index] = vim.tbl_extend("force", comment, data.locations[index])
          snapshot[index].root = space.root
        end
        space.evidence = data.evidence
        space.snapshot = snapshot
        space.remote = data.remote
        if space.remote then
          -- The worker leaves them out when they are as they were.
          space.remote.comments = space.remote.comments or held[data.root].remote.comments
          space.remote.snapshot = {}
          for index, comment in ipairs(space.remote.comments) do
            space.remote.snapshot[index] = vim.tbl_extend("force", comment, data.remote.locations[index])
            space.remote.snapshot[index].root = space.root
          end
          require("commentary.forge").keep_fresh(space.root, space.remote.pull)
        end
      end
    end
    recover_history = false
    local snapshot = collect(nil, combined_snapshot)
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
---@param seen table[]? Comments the user agreed to delete. Threads that are new or changed since are kept.
function M.clear(root, seen)
  assert_initialized()
  local cleared, kept = {}, 0
  for _, space in ipairs(root and { workspace_for_change(root) } or workspaces) do
    if seen then
      local own = vim.tbl_filter(function(comment) return comment.root == space.root end, seen)
      for _, thread in pairs(require("commentary.thread").build_thread_tree(own)) do
        local comments = vim.list_extend({ thread.root_comment }, thread.replies)
        local ok, reason = space.storage.delete(thread.root_comment.id, comments)
        kept = kept + ((ok or reason == "missing") and 0 or 1)
      end
    else
      space.storage.clear()
    end
    table.insert(cleared, space)
  end
  require("commentary.anchor").clear()
  finish_change(cleared, "editor")
  if kept > 0 then
    vim.notify(string.format("Comments cleared, except %d thread%s that changed in the meantime",
      kept, kept == 1 and "" or "s"), vim.log.levels.WARN)
  else
    vim.notify("All comments cleared")
  end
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

--- Get all comments, with their current locations, including those from a forge
---@param root string? Only those of this project
---@return table[]
function M.get_comments(root)
  assert_initialized()
  local anchor = require("commentary.anchor")
  if background then
    return anchor.current_positions(collect(root, combined_snapshot))
  end
  return anchor.resolve_all(collect(root, stored_comments))
end

--- Get the comments that are stored here, with their current locations
---@param root string? Only those of this project
---@return table[]
function M.get_local_comments(root)
  assert_initialized()
  if background then
    return require("commentary.anchor").current_positions(collect(root, function(space) return space.snapshot end))
  end
  return M.get_comments(root)
end

--- Get the pull request whose comments are shown in a project
---@param root string
---@return CommentaryForgePull?
function M.get_pull(root)
  local space = loaded_workspace(root)
  return space and space.remote and space.remote.pull
end

--- Whether the comments of a project were read
---@param root string
---@return boolean
function M.is_loaded(root)
  local space = loaded_workspace(root)
  return space ~= nil and space.known ~= nil
end

--- Get a specific comment by ID
---@param id string Comment ID
---@param root string?
---@return table?
function M.get_comment(id, root)
  local space, comment = find_comment(id, root)
  if not space then
    space, comment = find_remote_comment(id, root)
  end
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
  local function is_expected(root_comment)
    for _, field in ipairs(expected and { "id", "file", "line_start", "line_end", "anchor" } or {}) do
      if not vim.deep_equal(root_comment[field], expected[field]) then return false end
    end
    return true
  end
  if not is_expected(data.root_comment) then return false end
  local destination = context.root or workspace.root_for(vim.api.nvim_buf_get_name(context.bufnr))
  local updates
  if utils.is_file_comment(data.root_comment) then
    local captured = require("commentary.anchor").capture_file(context.bufnr, destination)
    updates = { file = captured.path, anchor = captured }
  else
    local captured = require("commentary.anchor").capture(vim.tbl_extend("force", context, { root = destination }))
    updates = {
      file = captured.path,
      line_start = context.line_start,
      line_end = context.line_end,
      context_lines = context.lines,
      anchor = captured,
    }
  end
  local space = workspace_for_change(data.root_comment.root)
  local changed = { space }
  if destination ~= space.root then
    local comments = vim.list_extend({ data.root_comment }, data.replies)
    local target = workspace_for_change(destination)
    -- Remove the thread only after it is saved in its new place.
    local copy = target.storage.adopt(vim.tbl_map(function(comment)
      return vim.tbl_extend("force", comment, updates)
    end, comments))
    if not space.storage.delete(data.root_comment.id, comments) then
      -- It changed while it was copied. Leave it as it is.
      target.storage.delete(copy)
      return false
    end
    table.insert(changed, target)
  else
    local move = require("commentary.storage.edits").update(data.root_comment.id, updates)
    local thread = space.storage.change(data.root_comment.id, function(thread)
      if not is_expected(thread[1]) then return nil, "changed" end
      return move(thread)
    end)
    if not thread then
      return false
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
---@param seen table? The comment as the user saw it. If it is different by now, nothing is changed.
---@return boolean success
---@return string? reason See commentary.storage.edits
---@return table? current The comment as it is now, if it changed
function M.update_comment(id, updates, root, seen)
  local space = find_comment(id, root)
  if not space then
    return false, missing_reason(id, root)
  end
  space = workspace_for_change(space.root)
  local ok, reason, current = space.storage.update(id, updates, seen)
  finish_change({ space }, ok and "editor" or "storage")
  return ok, reason, current
end

--- Mark a comment to be sent with the next review, or take the mark away
---@param comment table
---@param staged string|boolean The review that it is for, if that is known
---@return boolean success
---@return string? reason
function M.set_staged(comment, staged)
  local stored = M.get_comment(comment.id, comment.root)
  local metadata = vim.deepcopy(stored and stored.metadata or {})
  metadata.staged = staged or nil
  return M.update_comment(comment.id, { metadata = metadata }, comment.root)
end

--- Get the comments of a project that are marked for the next review
---@param root string
---@return table[]
function M.get_staged_comments(root)
  return vim.tbl_filter(utils.is_staged, M.get_comments(root))
end

--- Remove comments that a forge has now. The local replies to them stay.
---@param root string
---@param sent { comment: table, thread: string? }[] Each as it was sent, and its thread on the forge
---@return table[] changed Those that were edited since. They stay here, without the mark.
function M.hand_over(root, sent)
  assert_initialized()
  local space, changed = workspace_for_change(root), {}
  for _, item in ipairs(sent) do
    local seen = item.comment
    local thread, reason = space.storage.change(seen.id,
      require("commentary.storage.edits").hand_over(seen, item.thread))
    if not thread and reason ~= "missing" then
      table.insert(changed, seen)
      M.set_staged(seen, false)
    end
  end
  finish_change({ space }, "editor")
  return changed
end

--- Delete a comment and the replies after it
---@param id string Comment ID
---@param root string?
---@param seen table[]? Comments the user agreed to delete. If others would go too, nothing is deleted.
---@return boolean success
---@return string? reason
function M.delete_comment(id, root, seen)
  local space, comment = find_comment(id, root)
  if not space then
    return false, missing_reason(id, root)
  end
  space = workspace_for_change(space.root)
  local removed_comments = with_root(
    space,
    require("commentary.thread").get_comment_and_followups(comment, space.storage.get_all())
  )
  local success, reason = space.storage.delete(id, seen)
  if success then
    -- Report the logical cascade rather than storage-level identity changes
    -- caused by a rewrite.
    finish_change({ space }, "editor", { added = {}, removed = removed_comments, updated = {} })
  else
    finish_change({ space }, "storage")
  end
  return success, reason
end

--- Delete complete threads with one UI refresh and change event per batch.
---@param targets (string|{ id: string, root: string?, seen: table[]? })[] Thread IDs, and the comments that the user
--- agreed to delete
function M.delete_threads(targets)
  local threads = reload_threads()
  -- `gone` has the targets that do not exist any more.
  local result = { threads = 0, comments = 0, failures = {}, gone = {} }
  local seen, removed, changed = {}, {}, {}
  for _, target in ipairs(targets) do
    local id = type(target) == "table" and target.id or target
    local data = find_thread(threads, id, type(target) == "table" and target.root or nil)
    if not data then
      table.insert(result.failures, id .. ": thread no longer exists")
      table.insert(result.gone, target)
    elseif not seen[data] then
      seen[data] = true
      local space = workspace_for_change(data.root_comment.root)
      if not vim.list_contains(changed, space) then
        table.insert(changed, space)
      end
      -- Both backends delete the entire thread when given its root ID.
      local seen_comments = type(target) == "table" and target.seen or nil
      local ok, deleted, reason = pcall(space.storage.delete, data.root_comment.id, seen_comments)
      if ok and deleted then
        result.threads = result.threads + 1
        table.insert(result.gone, target)
        table.insert(removed, data.root_comment)
        vim.list_extend(removed, data.replies)
      else
        table.insert(result.failures, id .. ": " .. (ok and "not deleted, " .. require("commentary.storage.edits").explain(reason) or tostring(deleted)))
      end
    end
  end
  result.comments = #removed
  if #changed > 0 then
    finish_change(changed, "editor", { added = {}, updated = {}, removed = removed })
  end
  return result
end

--- Change and delete comments of a project, and add new ones, as edited together
--- in the preview. Each thread is changed completely or not at all.
---@param revisions { seen: table, text: string? }[] Without text, delete the comment
---@param additions table[] New comments
---@param root string? Defaults to the project of the current directory
---@return { seen: table, reason: string }[] failures Revisions that were not made
function M.revise_comments(revisions, additions, root)
  assert_initialized()
  local space = workspace_for_change(root or M.project_root())
  local threads, order, failures = {}, {}, {}
  for _, revision in ipairs(revisions) do
    local key = require("commentary.thread").key(revision.seen)
    if not threads[key] then
      threads[key] = {}
      table.insert(order, key)
    end
    table.insert(threads[key], revision)
  end
  for _, key in ipairs(order) do
    local thread, reason = space.storage.change(
      threads[key][1].seen.id,
      require("commentary.storage.edits").revise(threads[key])
    )
    if not thread then
      for _, revision in ipairs(threads[key]) do
        table.insert(failures, { seen = revision.seen, reason = reason })
      end
    end
  end
  for _, comment in ipairs(additions) do
    space.storage.add(comment)
  end
  finish_change({ space }, "editor")
  return failures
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

--- Get comments at specific location, except resolved ones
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
    if not comment.settled and anchor.is_attached(comment) and comment.line_start and last >= comment.line_start and line <= comment.line_end
      and anchor.absolute_file(comment.file, comment.root) == path then
      table.insert(results, comment)
    end
  end
  return results
end

--- Get the comments on a file as a whole, except resolved ones
---@param file string Absolute path, or a path from the project of the current directory
---@return table[]
function M.get_file_comments(file)
  local anchor = require("commentary.anchor")
  local path = anchor.absolute_file(file)
  return vim.tbl_filter(function(comment)
    return utils.is_file_comment(comment) and not comment.settled and anchor.is_attached(comment)
      and anchor.absolute_file(comment.file, comment.root) == path
  end, M.get_comments())
end

--- Add a reply to a comment
---@param parent_id string Parent comment ID (can be any comment in the thread)
---@param reply_text string Reply text
---@param root string?
---@return string|nil reply_id
---@return string? reason
function M.add_reply(parent_id, reply_text, root)
  local space, parent = find_comment(parent_id, root)
  if not space then
    space, parent = find_remote_comment(parent_id, root)
    if not space then
      return nil, "missing"
    end
    -- What is written here stays here: a local thread that belongs to the remote one.
    local thread_id, answer = parent.thread_id, nil
    for _, comment in ipairs(space.storage.get_all()) do
      if not comment.parent_id and (comment.metadata or {}).reply_to == thread_id then
        answer = answer or comment
      end
    end
    if not answer then
      space = workspace_for_change(space.root)
      local id = space.storage.add({
        scope = parent.scope,
        file = parent.file,
        line_start = parent.line_start,
        line_end = parent.line_end,
        context_lines = parent.context_lines,
        anchor = vim.deepcopy(parent.anchor),
        comment = reply_text,
        author = vim.fn.expand("$USER"),
        metadata = { reply_to = thread_id },
        replies = {},
      })
      finish_change({ space }, "editor")
      return id
    end
    parent = answer
  end
  space = workspace_for_change(space.root)

  -- Always create a reply to the thread, not nested under specific comment
  local id, reason = space.storage.add(require("commentary.thread").create_reply(parent, reply_text))

  finish_change({ space }, "editor")
  return id, reason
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
  require("commentary.forge").cancel()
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
