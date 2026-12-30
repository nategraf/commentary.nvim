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

--- Compare the reviewed commit with what the pull request started from, like the
--- forge does: with three lines of context, and hunks that are one line apart are
--- one. The settings of the user must not change that.
local function diff(root, base, commit, options, paths)
  local args = { "--literal-pathspecs", "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames",
    "--diff-algorithm=myers", "--indent-heuristic", "--unified=3", "--inter-hunk-context=1" }
  return sync.git(root, vim.list_extend(vim.list_extend(args, options), vim.list_extend({ base, commit, "--" }, paths)))
end

--- What a pull request did to a file.
---@param renames table<string, string> Old paths by the new ones
---@return { first: integer, last: integer }[]? ranges Lines that can have comments, or nil if the file is unchanged
local function changed_ranges(root, base, commit, path, renames)
  local text = diff(root, base, commit, {}, { path, renames[path] })
  if text == "" then return nil end
  local ranges = {}
  for start, count in ("\n" .. (text or "")):gmatch("\n@@ %-[%d,]+ %+(%d+),?(%d*) @@") do
    count = count == "" and 1 or tonumber(count)
    if count > 0 then
      table.insert(ranges, { first = tonumber(start), last = start + count - 1 })
    end
  end
  return ranges
end

--- The files that a pull request renamed: their old paths, by the new ones.
local function find_renames(root, base, commit)
  local renames = {}
  local parts = vim.split(diff(root, base, commit, { "--name-status", "--diff-filter=R", "-z" }, {}) or "", "\0", { plain = true })
  for index = 1, #parts - 2, 3 do
    renames[parts[index + 2]] = parts[index + 1]
  end
  return renames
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
---
--- There is none if the checked out commit is not, or no longer, in the pull request.
--- The comments could go to where their code is in the newest commit, but the user
--- has not seen it there.
---@return string? commit
---@return string? problem
local function reviewed_commit(root, provider, remote, pull)
  local below = sync.git(root, { "rev-list", "--first-parent", "--max-count=50", "HEAD" }) or ""
  for _, commit in ipairs(vim.split(below, "\n", { trimempty = true })) do
    if commit == pull.head or vim.list_contains(pull.commits, commit) then
      return pull.review and pull.head or commit
    elseif vim.list_contains(pull.former or {}, commit) then
      break
    end
  end
  return nil, "the checked out commit is not in the pull request, or not any more. Check out its newest one and look "
    .. "at your comments there first:\n  git fetch " .. remote .. " " .. provider.head_ref(pull.number)
    .. " && git switch --detach FETCH_HEAD"
end

--- Turn the comments of the editor into what the forge needs.
---@param commit string? The reviewed commit, or else `unplaced` says why there is none
---@return CommentaryForgeItem[] items
---@return { id: string, reason: string }[] problems
local function prepare(root, provider, remote, pull, commit, unplaced, comments)
  local names = {}
  for _, comment in ipairs(comments) do
    if commit and not comment.reply_to and not comment.lost then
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

  -- Finding renames compares all changed files, so only for files that are new.
  local renames
  local known = {}
  local function ranges_of(path)
    if known[path] then return known[path].ranges end
    if not renames and not sync.git(root, { "cat-file", "-e", base .. ":" .. path }) then
      renames = find_renames(root, base, commit)
    end
    known[path] = { ranges = changed_ranges(root, base, commit, path, renames or {}) }
    return known[path].ranges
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
    elseif not commit then
      problem = unplaced
    elseif not has_commit then
      problem = "this clone does not have the newest commit of the pull request; run\n  git fetch " .. remote .. " "
        .. provider.head_ref(pull.number)
    elseif pull.review and pull.review.commit ~= pull.head then
      problem = "your unfinished review on " .. pull.forge
        .. " is about an older commit; finish or delete that review there first"
    else
      local found
      found, problem = place(comment, commit, files)
      if found then
        item = vim.tbl_extend("force", item, found)
        local ranges = base and ranges_of(item.path)
        local function near_change(line)
          return vim.iter(ranges):any(function(range) return line >= range.first and line <= range.last end)
        end
        if base and not ranges then
          problem = "the pull request does not change this file"
        elseif ranges and not item.on_file and not (near_change(item.first) and near_change(item.last)) then
          problem = "it has to start and end within 3 lines of a change of the pull request"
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

--- Why comments could not be sent, as far as the last fetch and this clone tell.
--- This does not use the network.
---@param request table From commentary.forge: `root`, `path` of the cached pull request, and `comments`
---@return table result Only `problems`
function M.foresee(request)
  local pull = cache.read(request.path)
  -- Those that were cached by older versions do not tell what they are based on.
  if not pull or not pull.base then return { problems = {} } end
  pull.threads = cache.threads(pull)
  local provider, _, remote = sync.require_repository(request.root)
  local commit, unplaced = reviewed_commit(request.root, provider, remote, pull)
  local _, problems = prepare(request.root, provider, remote, pull, commit, unplaced, request.comments)
  return { problems = problems }
end

---@param request table From commentary.forge: `root`, `cache`, `number`, `comments`, and
---  `mode`: "check" only finds out what would happen, "alone" sends one comment, and
---  "review" a review with `event` and `body`. Without `event` it stays pending.
---@return table result `sent` lists comments that the forge has now, even if there is an `error`
function M.send(request)
  local root = request.root
  local provider, repository, remote = sync.require_repository(root)
  local pull = sync.update(request, provider, repository, request.number, {})
  local commit, unplaced = reviewed_commit(root, provider, remote, pull)
  if not commit and request.mode ~= "alone" then
    -- Also without comments, as a verdict is about code that was seen.
    return { error = "Nothing was sent: " .. unplaced }
  end
  local prepared, problems = prepare(root, provider, remote, pull, commit, unplaced, request.comments)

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

  -- What was just accepted can take a moment to be there.
  local arrived
  for attempt = 1, 4 do
    if attempt > 1 then vim.uv.sleep(1000) end
    local fetched, newest = pcall(sync.update, request, provider, repository, request.number, {})
    local missing = false
    arrived, taken = {}, {}
    for _, item in ipairs(items) do
      arrived[item.id] = fetched and find_sent(newest, item, taken) or nil
      missing = missing or accepted[item.id] and not arrived[item.id]
    end
    if not missing then break end
  end
  for _, item in ipairs(items) do
    if arrived[item.id] or accepted[item.id] then
      table.insert(sent, { id = item.id, thread = arrived[item.id] })
    end
  end
  return result
end

return M
