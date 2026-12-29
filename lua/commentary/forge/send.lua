--- Sends comments to a forge, in the background process.
---
--- Sending can stop halfway, also without telling whether the last step worked. So
--- the pull request is fetched before and after, and a comment that is there
--- already counts as sent. That makes it safe to try again.
local M = {}

local anchor = require("commentary.anchor")
local cache = require("commentary.forge.cache")
local sync = require("commentary.forge.sync")

local function normalize(text)
  return vim.trim((text:gsub("\r\n?", "\n")))
end

--- The line ranges of a file in which a review can have comments: the changes and
--- three lines around them.
---@return { first: integer, last: integer }[]? ranges Nil if this clone cannot tell
local function commentable(root, base, commit, path)
  local diff = base
    and sync.git(root, { "diff", "--no-color", "--no-ext-diff", "--unified=3", base, commit, "--", path })
  if not diff then
    return nil
  end
  local ranges = {}
  for start, count in ("\n" .. diff):gmatch("\n@@ %-[%d,]+ %+(%d+),?(%d*) @@") do
    count = count == "" and 1 or tonumber(count)
    table.insert(ranges, { first = tonumber(start), last = start + count - 1 })
  end
  -- The diff of an empty or binary file has no ranges.
  return (#ranges > 0 or diff == "") and ranges or nil
end

--- Where a comment is on the reviewed commit, or why it cannot be there.
---@param comment table From the editor
---@param commit string
---@param files table<string, table> Its files, by "commit:path" and by blob
---@return table? place
---@return string? problem
local function place(comment, commit, files)
  local stored = comment.anchor or {}
  local path = comment.file
  local file = files[commit .. ":" .. path]
  if not file and stored.path then
    path = stored.path
    file = files[commit .. ":" .. path]
  end
  if not file then
    return nil, "the file is not in the reviewed commit"
  end
  if comment.scope == "file" then
    return { path = path, on_file = true }
  end
  if stored.base_line_start and stored.base_line_end then
    if stored.base_blob == file.oid then
      return { path = path, first = stored.base_line_start, last = stored.base_line_end }
    end
    local original = files[stored.base_blob or ""]
    local moved = original
      and anchor._diff_projection(stored, table.concat(original.lines, "\n"), table.concat(file.lines, "\n"))
    if moved and moved.status == "attached" then
      return { path = path, first = moved.line_start, last = moved.line_end }
    end
  end
  -- Made on lines that were not committed yet, or whose commit is gone
  local found = anchor._content_candidates(stored, file.lines, false)
  if found[1] and (not found[2] or found[1].score > found[2].score) then
    return { path = path, first = found[1].line_start, last = found[1].line_end }
  end
  return nil, "its lines are not like that in the reviewed commit"
end

--- Find a comment among those of the pull request.
---@param pull CommentaryForgePull
---@param item CommentaryForgeItem
---@param taken table<string, true> Comments that others were found to be
---@return string? thread Its ID
local function find_sent(pull, item, taken)
  for _, thread in ipairs(pull.threads) do
    local same_place = item.reply_to == thread.id
    if not item.reply_to and thread.file == item.path then
      if item.on_file or thread.scope == "file" then
        same_place = item.on_file == true and thread.scope == "file"
      else
        same_place = not thread.old_side
          and (thread.line_end == item.last or (thread.anchor or {}).base_line_end == item.last)
      end
    end
    for index, comment in ipairs(same_place and thread.comments or {}) do
      if (item.reply_to or index == 1) and comment.mine and not taken[comment.id]
        and normalize(comment.comment) == item.text and comment.timestamp >= item.timestamp - 600 then
        taken[comment.id] = true
        return thread.id
      end
    end
  end
end

--- The commit that is reviewed: the checked out one, or the nearest one below local
--- commits. An unfinished review is about the newest commit, or cannot be used.
local function reviewed_commit(root, pull)
  for _, commit in ipairs(pull.review and {} or vim.list_extend({ cache.head(root) }, cache.commits(root))) do
    if commit == pull.head or vim.list_contains(pull.commits, commit) then
      return commit
    end
  end
  return pull.head
end

--- Turn the comments of the editor into what the forge needs.
---@return CommentaryForgeItem[] items
---@return { id: string, reason: string }[] problems
local function prepare(root, remote, pull, commit, comments)
  local names = {}
  for _, comment in ipairs(comments) do
    if not comment.reply_to and not comment.lost then
      local stored = comment.anchor or {}
      table.insert(names, commit .. ":" .. comment.file)
      if stored.path then table.insert(names, commit .. ":" .. stored.path) end
      if stored.base_blob then table.insert(names, stored.base_blob) end
    end
  end
  local has_commit, files, base = true, {}, nil
  if #names > 0 then
    has_commit = sync.git(root, { "cat-file", "-e", commit .. "^{commit}" }) ~= nil
    files = sync.read_files(root, names)
    base = sync.git(root, { "merge-base", pull.base, commit })
      or sync.git(root, { "merge-base", "refs/remotes/" .. remote .. "/" .. pull.base_name, commit })
    base = base and vim.trim(base)
  end

  local items, problems = {}, {}
  for _, comment in ipairs(comments) do
    local item = {
      id = comment.id, text = normalize(comment.text), timestamp = comment.timestamp, reply_to = comment.reply_to,
    }
    local problem
    if comment.lost then
      problem = "it answers a thread that is not in this pull request"
    elseif item.reply_to then
      if not vim.iter(pull.threads):any(function(thread) return thread.id == item.reply_to end) then
        problem = "the thread that it answers is gone"
      end
    elseif not has_commit then
      problem = "this clone does not have the newest commit of the pull request; run git fetch"
    elseif pull.review and pull.review.commit ~= pull.head then
      problem = "your unfinished review on " .. pull.forge
        .. " is about an older commit; finish or delete that review there first"
    else
      local found
      found, problem = place(comment, commit, files)
      if found then
        item = vim.tbl_extend("force", item, found)
        local ranges = commentable(root, base, commit, item.path)
        if ranges and #ranges == 0 then
          problem = "the pull request does not change this file"
        elseif ranges and not item.on_file and not vim.iter(ranges):any(function(range)
          return item.first >= range.first and item.last <= range.last
        end) then
          problem = "its lines are not near one change of the pull request"
        end
      end
    end
    if problem then
      table.insert(problems, { id = item.id, reason = problem })
    else
      table.insert(items, item)
    end
  end
  return items, problems
end

---@param request table From commentary.forge: `root`, `number`, `comments`, and
---  `mode`: "check" only finds out what would happen, "alone" sends one comment, and
---  "review" a review with `event` and `body`. Without `event` it stays pending.
---@return table result `sent` lists comments that the forge has now, even if there is an `error`
function M.send(request)
  local root = request.root
  local provider, repository, remote = sync.require_repository(root)
  local pull = sync.update(root, provider, repository, request.number, {})
  local commit = reviewed_commit(root, pull)
  local prepared, problems = prepare(root, remote, pull, commit, request.comments)

  local items, sent, taken, drafts = {}, {}, {}, 0
  for _, item in ipairs(prepared) do
    local thread = find_sent(pull, item, taken)
    if thread then
      table.insert(sent, { id = item.id, thread = thread })
    else
      table.insert(items, item)
    end
  end
  for _, thread in ipairs(pull.threads) do
    for _, comment in ipairs(thread.comments) do
      if comment.pending and comment.mine then drafts = drafts + 1 end
    end
  end
  local result = {
    own = pull.own, behind = commit ~= pull.head or nil, problems = problems, sent = sent, drafts = drafts,
    waiting = #items,
  }
  if request.mode == "check" or #problems > 0 then
    return result
  end

  local accepted = {}
  local function send_alone()
    for _, item in ipairs(items) do
      local answered
      for _, thread in ipairs(pull.threads) do
        if thread.id == item.reply_to then answered = thread.comments[1] end
      end
      provider.submit_alone(repository, pull, commit, item, answered)
      accepted[item.id] = true
    end
  end
  local function send_review()
    local review = pull.review and pull.review.id
    if not review then
      local first = vim.tbl_filter(provider.can_start_with, items)
      local complete = #first == #items
      review = provider.start_review(pull, commit, first, complete and request.event or nil,
        complete and request.body or nil)
      for _, item in ipairs(first) do accepted[item.id] = true end
      if complete then return end
    end
    for _, item in ipairs(items) do
      if not accepted[item.id] then
        provider.add_to_review(review, item)
        accepted[item.id] = true
      end
    end
    if request.event then
      provider.submit_review(review, request.event, request.body)
    end
  end
  local ok, err = pcall(request.mode == "alone" and send_alone or send_review)
  result.error = not ok and tostring(err) or nil

  local fetched, newest = pcall(sync.update, root, provider, repository, request.number, {})
  taken = {}
  for _, item in ipairs(items) do
    local thread = fetched and find_sent(newest, item, taken) or nil
    if thread or accepted[item.id] then
      table.insert(sent, { id = item.id, thread = thread })
    end
  end
  return result
end

return M
