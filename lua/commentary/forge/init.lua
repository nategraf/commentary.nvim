--- Comments of pull requests, which others keep: they are shown here, but not
--- changed. A background process fetches them into a cache, and the usual refresh
--- of the comments reads them from there (see commentary.state).
---
--- Local comments can be sent. Once the forge has one, it is removed here, and shown
--- like the others from there.
local M = {}

local runtime = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h:h")
local running = {} ---@type table<string, vim.SystemObj> by project
local running_quietly = {} ---@type table<string, boolean> Whether the user did not ask for that
local sending = {} ---@type table<string, boolean> Whether it changes something on the forge
local queue = {} ---@type table<string, function[]> What to do after that, by project
local summaries = {} ---@type table<string, string> Those of reviews that are not submitted yet, by project
local foreseen = {} ---@type table<string, table[]> Comments to look at in M.foresee(), by project
local tried = {} ---@type table<string, integer> When a cached pull request was last fetched again

local function plural(count, word)
  return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

local function describe(result)
  local text = string.format("%s #%d: %s\n%s", result.forge, result.number, result.title, plural(result.open, "open thread"))
  if result.threads > result.open then
    text = text .. string.format(", %d resolved", result.threads - result.open)
  end
  if (result.general or 0) > 0 then
    text = text .. ", " .. plural(result.general, "general comment")
  end
  return text .. ((result.new or 0) > 0 and ", " .. plural(result.new, "new comment") or "")
    .. (result.moved and "\n" .. result.moved or "")
end

--- Read the number in "123", "#123" or the address of a pull request.
---@param text string
---@return integer?
function M.parse_number(text)
  return tonumber(text:match("^#?(%d+)$") or text:match("^https?://[^/]+/[^/]+/[^/]+/pull/(%d+)"))
end

--- Start the background process.
---@param root string
---@param request table
---@param timeout integer
---@param on_exit fun(process: vim.SystemCompleted)
---@return vim.SystemObj? process Nil if it did not start; on_exit() is called then too
local function start(root, request, timeout, on_exit)
  local ok, process = pcall(vim.system, { vim.v.progpath, "--headless", "--noplugin", "-u", "NONE", "-n", "-i", "NONE",
    "-l", runtime .. "/lua/commentary/worker.lua" }, {
    stdin = vim.json.encode(vim.tbl_extend("force", {
      runtime = runtime, cwd = vim.fn.getcwd(), config = vim.empty_dict(), buffers = {}, root = root,
      cache = require("commentary.workspace").remote_directory(root),
    }, request)),
    text = true,
    timeout = timeout,
  }, on_exit)
  if ok then return process end
  on_exit({ code = -1, signal = 0, stderr = tostring(process) })
end

--- Run the background process for something that uses the network. There is one at a
--- time for each project.
---@param root string
---@param request table
---@param callback fun(result: table) With `error` if it failed
local function run(root, request, callback)
  local on_exit = vim.schedule_wrap(function(process)
    running[root], running_quietly[root], sending[root] = nil, nil, nil
    local ok, result = pcall(vim.json.decode, process.stdout or "")
    if not ok or type(result) ~= "table" then
      local reason = process.code == 124 and "it took too long" or vim.trim(process.stderr or "")
      result = { error = "The background process failed: " .. reason }
    end
    callback(result)
    local next_run = not running[root] and table.remove(queue[root] or {}, 1)
    if next_run then next_run() end
  end)
  local process = start(root, request, 180000, on_exit)
  if process then
    running[root], running_quietly[root] = process, request.again
    sending[root] = request.mode ~= nil and request.mode ~= "check" or nil
  end
end

--- Fetch the review comments of a pull request.
---@param root string Project
---@param number integer? Without it, the pull request of the checked out commit
---@param options { again: boolean? }? The pull request is shown already: only tell about new comments
function M.fetch(root, number, options)
  local quiet = (options or {}).again == true
  if running[root] then
    if quiet then
      return
    elseif running_quietly[root] and #(queue[root] or {}) == 0 then
      queue[root] = { function() M.fetch(root, number) end }
    else
      vim.notify("The review comments are being fetched already")
    end
    return
  end
  if not quiet then vim.notify("Fetching review comments…") end
  run(root, { operation = "fetch", number = number, again = quiet }, function(result)
    if result.error then
      if not quiet then vim.notify(result.error, vim.log.levels.ERROR) end
    elseif result.choices then
      if quiet then return end
      vim.ui.select(result.choices, {
        prompt = "The checked out commit is in several pull requests:",
        format_item = function(pull) return string.format("#%d %s (%s)", pull.number, pull.title, pull.state) end,
      }, function(pull)
        if pull then M.fetch(root, pull.number) end
      end)
    else
      require("commentary.state").request_sync(function()
        if not quiet or (result.new or 0) > 0 or result.moved then vim.notify(describe(result)) end
      end)
    end
  end)
end

--- Why a comment cannot be sent, whatever the pull request.
---@param comment table
---@return string?
function M.unsendable(comment)
  if comment.source then
    return "This comment is on " .. comment.source .. " already"
  elseif require("commentary.utils").is_topic(comment) then
    return "Topics, and answers to the discussion of a pull request, cannot be sent yet"
  elseif comment.parent_id and not comment.reply_to then
    return "Only the first comment of a local thread can be sent, or an answer to a comment of the pull request"
  end
end

--- What to mark a comment with that is for a review: the pull request that is
--- shown, so that it does not end up in the review of another one.
---@param root string
---@return string|true
function M.review_of(root)
  local pull = require("commentary.state").get_pull(root)
  return pull and pull.url or true
end

--- The staged comments for the pull request that is shown.
---@param root string
---@return table[] comments
---@return integer others How many are for other pull requests
function M.staged(root)
  local review, others = M.review_of(root), 0
  local comments = vim.tbl_filter(function(comment)
    local own = comment.metadata.staged == true or review == true or comment.metadata.staged == review
    others = others + (own and 0 or 1)
    return own
  end, require("commentary.state").get_staged_comments(root))
  return comments, others
end

local function summarize(comment)
  local text = comment.comment:match("^[^\n]*")
  if vim.fn.strchars(text) > 60 then
    text = vim.fn.strcharpart(text, 0, 59) .. "…"
  end
  return require("commentary.utils").location(comment) .. ": " .. text
end

--- Comments by others here, such as agents, are sent under the name of the user.
local function other_author(comment)
  local author = comment.author
  return author and author ~= vim.fn.expand("$USER") and author or nil
end

--- What the background process needs to know about comments.
local function describe_comments(comments)
  return vim.tbl_map(function(comment)
    return {
      id = comment.id,
      text = comment.comment,
      timestamp = comment.timestamp,
      file = comment.file,
      scope = comment.scope,
      anchor = type(comment.anchor) == "table" and comment.anchor or nil,
      reply_to = comment.reply_to,
      -- An answer to a thread that is not shown
      lost = not comment.reply_to and (comment.metadata or {}).reply_to and true or nil,
    }
  end, comments)
end

--- Warn if a comment that was just staged could not be sent like that. This happens
--- in the background, for all that are staged at once.
---@param comment table
function M.foresee(comment)
  local root = comment.root
  if foreseen[root] then
    table.insert(foreseen[root], comment)
    return
  end
  foreseen[root] = { comment }
  vim.schedule(function()
    local comments = foreseen[root] or {}
    foreseen[root] = nil
    local state = require("commentary.state")
    local pull = state.get_pull(root)
    if not pull or #comments == 0 then return end
    start(root, { operation = "foresee", path = pull.path, comments = describe_comments(comments) }, 10000,
      vim.schedule_wrap(function(process)
        local ok, result = pcall(vim.json.decode, process.stdout or "")
        local lines = {}
        for _, problem in ipairs(ok and type(result) == "table" and result.problems or {}) do
          local current = state.get_comment(problem.id, root)
          if current and require("commentary.utils").is_staged(current) then
            table.insert(lines, summarize(current) .. "\n  " .. problem.reason)
          end
        end
        if #lines > 0 then
          vim.notify("Staged, but this cannot be sent as it is:\n" .. table.concat(lines, "\n"), vim.log.levels.WARN)
        end
      end))
  end)
end

--- Send comments, or find out what sending them would do.
---@param root string
---@param pull CommentaryForgePull
---@param comments table[]
---@param request table `mode`, `event` and `body` as for commentary.forge.send
---@param callback fun(result: table, problems: string?)
local function send(root, pull, comments, request, callback)
  if running[root] then
    -- Usually a refresh. Go on after it.
    queue[root] = queue[root] or {}
    table.insert(queue[root], function() send(root, pull, comments, request, callback) end)
    return
  end
  local by_id = {}
  request = vim.tbl_extend("force", request, { operation = "send", number = pull.number })
  for _, comment in ipairs(comments) do by_id[comment.id] = comment end
  request.comments = describe_comments(comments)
  run(root, request, function(result)
    if #(result.problems or {}) > 1 then
      local items = vim.tbl_map(function(problem)
        local comment = by_id[problem.id]
        return { filename = comment.root .. "/" .. comment.file, lnum = comment.line_start or 1, text = problem.reason }
      end, result.problems)
      table.sort(items, function(a, b)
        return a.filename < b.filename or (a.filename == b.filename and a.lnum < b.lnum)
      end)
      vim.fn.setqflist({}, " ", { title = "Comments that cannot be sent", items = items })
    end
    local problems = vim.tbl_map(function(problem)
      return summarize(by_id[problem.id]) .. "\n  " .. problem.reason
    end, result.problems or {})
    local sent = vim.tbl_map(function(item)
      return { comment = by_id[item.id], thread = item.thread }
    end, result.sent or {})
    local state = require("commentary.state")
    if #sent > 0 then
      for _, comment in ipairs(state.hand_over(root, sent)) do
        vim.notify("This comment changed while it was sent. The new text is still here, not staged:\n"
          .. summarize(comment), vim.log.levels.WARN)
      end
    end
    state.request_sync()
    local count = #problems
    if count > 5 then
      problems = vim.list_extend(vim.list_slice(problems, 1, 5), { string.format("… and %d more", count - 5) })
    end
    if count > 1 then table.insert(problems, "They are in the quickfix list") end
    callback(result, count > 0 and table.concat(problems, "\n") or nil)
  end)
end

local function shown_pull(root)
  local pull = require("commentary.state").get_pull(root)
  if not pull then
    vim.notify("No pull request is shown; fetch it first with :CommentaryFetch", vim.log.levels.WARN)
  end
  return pull
end

local function name_of(pull)
  return string.format("%s #%d", pull.forge, pull.number)
end

--- Send one comment at once, outside of a review. Asks first.
---@param comment table
function M.submit(comment)
  local problem = M.unsendable(comment)
  if problem then
    vim.notify(problem, vim.log.levels.WARN)
    return
  end
  local pull = shown_pull(comment.root)
  if not pull then return end
  local lines = vim.split(comment.comment, "\n", { plain = true })
  if #lines > 12 then
    lines = vim.list_extend(vim.list_slice(lines, 1, 12), { string.format("… and %d more lines", #lines - 12) })
  end
  local author = other_author(comment)
  local prompt = string.format("Send this comment%s to %s now, under your name?\n%s\n\n%s\n%s",
    author and " by " .. author or "", name_of(pull), pull.title,
    require("commentary.utils").location(comment), table.concat(lines, "\n"))
  if vim.fn.confirm(prompt, "&Send\n&Cancel", 2) ~= 1 then return end
  vim.notify("Sending the comment…")
  send(comment.root, pull, { comment }, { mode = "alone" }, function(result, problems)
    if #(result.sent or {}) > 0 then
      vim.notify("The comment is on " .. name_of(pull))
    else
      vim.notify("The comment was not sent, and is still here:\n" .. (result.error or problems or ""),
        vim.log.levels.ERROR)
    end
  end)
end

local outcomes = {
  { event = "COMMENT", label = "Comment, without a verdict", title = "Comment on" },
  { event = "APPROVE", label = "Approve", title = "Approve", verdict = true },
  { event = "REQUEST_CHANGES", label = "Request changes", title = "Request changes in", verdict = true },
  { label = "Send as drafts, and finish on the website" },
}

--- Finish the review: send the staged comments, with a verdict and a summary.
---@param root string
function M.finish(root)
  local pull = shown_pull(root)
  if not pull then return end
  -- Send exactly the comments that are counted here, not some that are staged later.
  local comments, others = M.staged(root)

  local function finish(outcome, body)
    vim.notify("Sending the review…")
    send(root, pull, comments, { mode = "review", event = outcome.event, body = body }, function(result, problems)
      if result.error or problems then
        local arrived = #(result.sent or {})
        vim.notify("The review is not finished:\n" .. (result.error or problems)
          .. (arrived > 0 and string.format("\n%s got to %s.", plural(arrived, "comment"), pull.forge) or "")
          .. "\nWhat was not sent is still here. Finish the review again to go on.", vim.log.levels.ERROR)
        return
      end
      summaries[root] = nil
      vim.notify(outcome.event and "Your review of " .. name_of(pull) .. " is submitted"
        or "The drafts are on " .. pull.forge .. ". Finish the review at " .. pull.url .. "/files")
    end)
  end

  vim.notify("Checking the review…")
  send(root, pull, comments, { mode = "check" }, function(check, problems)
    if check.error or problems then
      vim.notify(check.error or "Nothing was sent. Move or unstage these comments first:\n" .. problems,
        vim.log.levels.ERROR)
      return
    end
    local count, drafts = check.waiting, check.drafts
    local authors = {}
    for _, comment in ipairs(comments) do
      local author = other_author(comment)
      if author and not vim.list_contains(authors, author) then table.insert(authors, author) end
    end
    local prompt = string.format("Review of %s, with %s%s%s%s%s:", name_of(pull), plural(count, "staged comment"),
      #authors > 0 and " (some by " .. table.concat(authors, ", ") .. ", sent under your name)" or "",
      drafts > 0 and " and " .. plural(drafts, "draft") .. " from " .. pull.forge or "",
      others > 0 and ", without " .. others .. " for other pull requests" or "",
      check.behind and "; it has newer commits than this one" or "")
    local choices = vim.tbl_filter(function(outcome)
      return not (outcome.verdict and check.own) and (outcome.event ~= nil or count > 0)
    end, outcomes)
    if count > 0 then
      table.insert(choices, { label = "Show the staged comments first", show = true })
    end
    vim.ui.select(choices, {
      prompt = prompt,
      format_item = function(outcome) return outcome.label end,
    }, function(outcome)
      if not outcome then return end
      if outcome.show then return require("commentary.list").list_threads("staged") end
      if not outcome.event then return finish(outcome) end
      local started = false
      local title = string.format(" %s %s: summary (C-CR to submit) ", outcome.title, name_of(pull))
      require("commentary.ui").show_comment_input(function(text)
        -- Written or closed: keep it for the next time.
        if text then
          summaries[root] = text
          vim.notify("The summary is kept, and the review is not submitted yet")
        end
      end, nil, title, summaries[root] or "", function(text)
        if started then return false, "The review is being sent already" end
        summaries[root] = text
        text = vim.trim(text)
        if text == "" and (outcome.event == "REQUEST_CHANGES" or (outcome.event == "COMMENT" and count + drafts == 0)) then
          return false, "This needs a summary"
        end
        started = true
        finish(outcome, text ~= "" and text or nil)
        return true
      end)
    end)
  end)
end

--- Fetch a pull request that is shown again, when that was some time ago.
---@param root string
---@param pull CommentaryForgePull
function M.keep_fresh(root, pull)
  local interval = require("commentary.config").get("forge.refresh_seconds")
  local last = math.max(pull.fetched_at, tried[pull.path] or 0)
  if interval and os.time() - last >= interval then
    tried[pull.path] = os.time()
    M.fetch(root, pull.number, { again = true })
  end
end

--- Whether comments are being fetched.
function M.is_running()
  return next(running) ~= nil
end

--- Wait for comments that are being sent, before Neovim exits. If it takes longer,
--- they are sent as well, but stay here until the review is finished again.
function M.finish_sending()
  if next(sending) then
    vim.api.nvim_echo({ { "Sending comments…" } }, false, {})
    vim.cmd("redraw")
    vim.wait(20000, function() return next(sending) == nil end, 20)
  end
end

--- Stop fetching.
function M.cancel()
  for _, process in pairs(running) do process:kill("sigterm") end
  tried, queue, summaries, foreseen = {}, {}, {}, {}
end

return M
