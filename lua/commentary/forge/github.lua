--- GitHub, through its command line program `gh`, which has the user's login.
--- It waits for the answers, so it runs in the background process (see
--- commentary.forge.sync). Only the functions for sending change something there.
local M = { name = "GitHub", select = require("commentary.forge.commits").select }

---@class CommentaryForgeRepository
---@field owner string
---@field name string

--- The repository behind the address of a Git remote, if it is on GitHub.
---@param url string
---@return CommentaryForgeRepository?
function M.repository(url)
  url = url:gsub("/+$", ""):gsub("%.git$", "")
  local host, owner, name = url:match("^%a[%w+.-]*://([^/]+)/([^/]+)/([^/]+)$")
  if not host then
    host, owner, name = url:match("^([^/:]+):/?([^/]+)/([^/]+)$")
  end
  host = host and host:gsub("^.*@", ""):gsub(":%d+$", ""):lower()
  if host == "github.com" or host == "www.github.com" or host == "ssh.github.com" then
    return { owner = owner, name = name }
  end
end

--- Call the API and wait for the answer.
---@param path string
---@param payload table
---@return table
local function call(path, payload)
  local command = { "gh", "api", path, "--hostname", "github.com", "--method", "POST", "--input", "-" }
  local ok, process = pcall(vim.system, command, {
    stdin = vim.json.encode(payload),
    env = { GH_PROMPT_DISABLED = "1", NO_COLOR = "1" },
    timeout = 60000,
  })
  if not ok then
    error("GitHub needs the program gh, from https://cli.github.com", 0)
  end
  local result = process:wait()
  local decoded, answer = pcall(vim.json.decode, result.stdout or "", { luanil = { object = true, array = true } })
  if decoded and type(answer) == "table" then
    local problems = {}
    for _, problem in ipairs(type(answer.errors) == "table" and answer.errors or {}) do
      table.insert(problems, tostring(type(problem) == "table" and (problem.message or problem.code) or problem))
    end
    if #problems > 0 then
      error("GitHub: " .. table.concat(problems, "; "), 0)
    elseif result.code == 0 then
      return answer
    elseif answer.message then
      error("GitHub: " .. tostring(answer.message), 0)
    end
  end
  local message = vim.trim(result.stderr or "")
  error("GitHub: " .. (message ~= "" and message or "no answer"), 0)
end

local function ask(query, variables)
  return call("graphql", { query = query, variables = variables }).data or error("GitHub: no answer", 0)
end

--- Ask something that changes nothing. GitHub fails now and then, so try twice.
local function read(query, variables)
  local ok, answer = pcall(ask, query, variables)
  if ok then return answer end
  vim.uv.sleep(500)
  return ask(query, variables)
end

--- Find the pull requests that have a commit. The search also covers branches in
--- forks, which the pull requests of a commit object do not.
---@param repository CommentaryForgeRepository
---@param commits string[] The checked out commit, then the ones below it
---@return { number: integer, title: string, state: string }[] pulls Several if the user has to choose
function M.find(repository, commits)
  local variables, declared, searches = {}, {}, {}
  for index = 1, math.min(#commits, 5) do
    local name = "q" .. index
    variables[name] = string.format("repo:%s/%s is:pr %s", repository.owner, repository.name, commits[index])
    table.insert(declared, "$" .. name .. ":String!")
    table.insert(searches, string.format("%s:search(query:$%s,type:ISSUE,first:10){nodes{...on PullRequest{"
      .. "number title state headRefOid mergeCommit{oid} commits(last:100){totalCount nodes{commit{oid}}}}}}", name, name))
  end
  local data = read("query(" .. table.concat(declared, ",") .. "){" .. table.concat(searches, " ") .. "}", variables)
  for index = 1, #searches do
    local commit, found = commits[index], {}
    for _, pull in ipairs((data["q" .. index] or {}).nodes or {}) do
      -- A pull request can also be found because its text mentions the commit.
      local has = pull.headRefOid == commit or (pull.mergeCommit or {}).oid == commit
        or pull.commits.totalCount > #pull.commits.nodes
      for _, node in ipairs(pull.commits.nodes) do
        has = has or node.commit.oid == commit
      end
      -- Commits below the checked out one can be of older, merged pull requests.
      if has and (index == 1 or pull.state == "OPEN") then
        local item = { number = pull.number, title = pull.title, state = pull.state:lower() }
        if pull.headRefOid == commit and pull.state == "OPEN" then
          return { item }
        end
        table.insert(found, item)
      end
    end
    if #found > 0 then
      return found
    end
  end
  return {}
end

local any_fields = "id fullDatabaseId body createdAt url isMinimized minimizedReason viewerDidAuthor author{__typename login} "
local comment_fields = any_fields .. "state originalCommit{oid} diffHunk"

-- What is said about the pull request as a whole
local discussion_fields = "comments(first:100,after:$comments){pageInfo{hasNextPage endCursor} nodes{" .. any_fields .. "}} "
  .. "summaries:reviews(first:100,after:$reviews,states:[APPROVED,CHANGES_REQUESTED,COMMENTED,DISMISSED]){"
  .. "pageInfo{hasNextPage endCursor} nodes{" .. any_fields .. "state submittedAt}}"

local discussion_query = "query($owner:String!,$name:String!,$number:Int!,$comments:String,$reviews:String){"
  .. "repository(owner:$owner,name:$name){pullRequest(number:$number){" .. discussion_fields .. "}}}"

local pull_query = [[
query($owner:String!,$name:String!,$number:Int!,$after:String,$first:Boolean!,$comments:String,$reviews:String){
  repository(owner:$owner,name:$name){pullRequest(number:$number){
    id number title url state headRefOid baseRefOid baseRefName viewerDidAuthor
    body createdAt author{__typename login}
    ... @include(if:$first){]] .. discussion_fields .. [[}
    reviews(states:PENDING,first:5){nodes{id viewerDidAuthor commit{oid}}}
    commits(last:100) @include(if:$first){nodes{commit{oid}}}
    reviewThreads(first:50,after:$after){
      pageInfo{hasNextPage endCursor}
      nodes{
        id isResolved isOutdated path line startLine originalLine originalStartLine diffSide subjectType
        comments(first:50){pageInfo{hasNextPage endCursor} nodes{]] .. comment_fields .. [[}}
      }
    }
  }}
}]]

local comments_query = "query($id:ID!,$after:String){node(id:$id){...on PullRequestReviewThread{"
  .. "comments(first:100,after:$after){pageInfo{hasNextPage endCursor} nodes{" .. comment_fields .. "}}}}}"

--- Seconds since 1970 of a time such as 2026-12-16T11:31:00Z.
local function parse_time(text)
  local year, month, day, hour, min, sec = (text or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not year then
    return 0
  end
  year, month, day = tonumber(year), tonumber(month), tonumber(day)
  -- Days since 1970, with years that start in March, so that leap days are last.
  if month <= 2 then
    year, month = year - 1, month + 12
  end
  local days = 365 * year + math.floor(year / 4) - math.floor(year / 100) + math.floor(year / 400)
    + math.floor((153 * (month - 3) + 2) / 5) + day - 1 - 719468
  return days * 86400 + tonumber(hour) * 3600 + tonumber(min) * 60 + tonumber(sec)
end

local function convert_comment(comment)
  local text = (comment.body or ""):gsub("\r\n?", "\n")
  if comment.isMinimized then
    text = "(Hidden on GitHub" .. (comment.minimizedReason and ": " .. comment.minimizedReason:lower() or "") .. ")"
  end
  return {
    id = comment.id,
    author = comment.author and comment.author.login or "ghost",
    timestamp = parse_time(comment.createdAt),
    comment = text,
    url = comment.url,
    pending = comment.state == "PENDING" or nil,
    mine = comment.viewerDidAuthor or nil,
    bot = comment.author and comment.author.__typename == "Bot" or nil,
    rest_id = comment.fullDatabaseId and tostring(comment.fullDatabaseId),
  }
end

local verdicts = { APPROVED = "Approved", CHANGES_REQUESTED = "Requested changes", DISMISSED = "Review dismissed" }

--- What is said about a pull request as a whole, as one thread: its description, the
--- comments below that, and the summaries of reviews.
---@param repository CommentaryForgeRepository
---@param page table The first answer about the pull request
---@return table?
local function discussion(repository, page)
  local comments = {}
  if vim.trim(page.body or "") ~= "" then
    table.insert(comments, convert_comment({ id = page.id, body = page.body, createdAt = page.createdAt, url = page.url,
      author = page.author, viewerDidAuthor = page.viewerDidAuthor }))
  end
  local more = page
  while more do
    for _, comment in ipairs(more.comments.nodes) do
      table.insert(comments, convert_comment(comment))
    end
    for _, review in ipairs(more.summaries.nodes) do
      local verdict, text = verdicts[review.state], vim.trim(review.body or "")
      -- Without either, it only has comments on the code.
      if verdict or text ~= "" then
        local comment = convert_comment(review)
        comment.timestamp = parse_time(review.submittedAt or review.createdAt)
        comment.verdict = verdict and review.state
        if verdict then
          comment.comment = "**" .. verdict .. "**" .. (text ~= "" and "\n\n" .. comment.comment or "")
        end
        table.insert(comments, comment)
      end
    end
    local next_comments, next_reviews = more.comments.pageInfo, more.summaries.pageInfo
    more = (next_comments.hasNextPage or next_reviews.hasNextPage) and read(discussion_query, {
      owner = repository.owner, name = repository.name, number = page.number,
      comments = next_comments.endCursor, reviews = next_reviews.endCursor,
    }).repository.pullRequest or nil
  end
  if #comments == 0 then return nil end
  local position = {}
  for index, comment in ipairs(comments) do position[comment] = index end
  table.sort(comments, function(a, b)
    return a.timestamp < b.timestamp or (a.timestamp == b.timestamp and position[a] < position[b])
  end)
  return { id = page.id .. "-discussion", scope = "topic", title = "Discussion of #" .. page.number, comments = comments }
end

--- Fetch a pull request with its review threads and discussion.
---@param repository CommentaryForgeRepository
---@param number integer
---@return CommentaryForgePull
function M.fetch(repository, number)
  local pull, after
  repeat
    local data = read(pull_query, {
      owner = repository.owner, name = repository.name, number = number, after = after, first = pull == nil,
    })
    local page = data.repository and data.repository.pullRequest
    if not page then
      error(string.format("GitHub: %s/%s has no pull request %d", repository.owner, repository.name, number), 0)
    end
    if not pull then
      pull = {
        number = page.number,
        title = page.title,
        url = page.url,
        state = page.state:lower(),
        head = page.headRefOid,
        commits = vim.tbl_map(function(node) return node.commit.oid end, page.commits.nodes),
        id = page.id,
        base = page.baseRefOid,
        base_name = page.baseRefName,
        own = page.viewerDidAuthor or nil,
        author = page.author and page.author.login or "ghost",
        threads = { discussion(repository, page) },
      }
      for _, review in ipairs(page.reviews.nodes) do
        if review.viewerDidAuthor then
          pull.review = { id = review.id, commit = (review.commit or {}).oid }
        end
      end
    end
    for _, thread in ipairs(page.reviewThreads.nodes) do
      local nodes, info = thread.comments.nodes, thread.comments.pageInfo
      while info.hasNextPage do
        local more = read(comments_query, { id = thread.id, after = info.endCursor }).node.comments
        vim.list_extend(nodes, more.nodes)
        info = more.pageInfo
      end
      if nodes[1] then
        -- A thread on one line that is outdated can have a start line that means nothing.
        local ranged = thread.originalStartLine ~= nil
        local function range(start, last)
          return last and { first = ranged and math.min(start or last, last) or last, last = last }
        end
        table.insert(pull.threads, {
          id = thread.id,
          path = thread.path,
          on_file = thread.subjectType == "FILE",
          old_side = thread.diffSide == "LEFT",
          resolved = thread.isResolved,
          outdated = thread.isOutdated,
          -- On the newest commit of the pull request
          current = range(thread.startLine, thread.line),
          -- On the commit that the comment was made at
          original = range(thread.originalStartLine, thread.originalLine),
          original_commit = (nodes[1].originalCommit or {}).oid,
          hunk = nodes[1].diffHunk,
          comments = vim.tbl_map(convert_comment, nodes),
        })
      end
    end
    after = page.reviewThreads.pageInfo.hasNextPage and page.reviewThreads.pageInfo.endCursor or nil
  until not after
  return pull
end

--- Where Git gets the newest commit of a pull request, also from a fork.
---@param number integer
function M.head_ref(number)
  return string.format("pull/%d/head", number)
end

-- Sending

--- A comment to send. Without `reply_to` it starts a thread at its place.
---@class CommentaryForgeItem
---@field id string
---@field text string
---@field timestamp integer
---@field reply_to string? Thread that it answers
---@field path string?
---@field on_file boolean?
---@field first integer? Lines on the reviewed commit
---@field last integer?

local function thread_input(item)
  local ranged = item.first < item.last
  return {
    path = item.path, body = item.text, line = item.last, side = "RIGHT",
    startLine = ranged and item.first or nil, startSide = ranged and "RIGHT" or nil,
  }
end

--- Start a review, with all of its first comments or not at all. Each user can have
--- one unfinished review of a pull request.
---@param pull CommentaryForgePull
---@param commit string The reviewed commit
---@param items CommentaryForgeItem[] Only those that can_start_with() allows
---@param event "COMMENT"|"APPROVE"|"REQUEST_CHANGES"|nil Finish it at once; without it, it stays pending
---@param body string?
---@return string review
function M.start_review(pull, commit, items, event, body)
  local input = { pullRequestId = pull.id, commitOID = commit, event = event, body = body }
  if #items > 0 then input.threads = vim.tbl_map(thread_input, items) end
  local data = ask("mutation($input:AddPullRequestReviewInput!){addPullRequestReview(input:$input){"
    .. "pullRequestReview{id}}}", { input = input })
  local review = (data.addPullRequestReview or {}).pullRequestReview
  return review and review.id or error("GitHub did not start the review", 0)
end

--- Whether a comment can be part of start_review(). Others are added to it.
---@param item CommentaryForgeItem
function M.can_start_with(item)
  return not item.reply_to and not item.on_file
end

--- Add a comment to an unfinished review.
---@param review string
---@param item CommentaryForgeItem
function M.add_to_review(review, item)
  local added
  if item.reply_to then
    local data = ask("mutation($input:AddPullRequestReviewThreadReplyInput!){"
      .. "addPullRequestReviewThreadReply(input:$input){comment{id}}}",
      { input = { pullRequestReviewId = review, pullRequestReviewThreadId = item.reply_to, body = item.text } })
    added = (data.addPullRequestReviewThreadReply or {}).comment
  else
    local input = item.on_file and { path = item.path, body = item.text, subjectType = "FILE" } or thread_input(item)
    input.pullRequestReviewId = review
    local data = ask("mutation($input:AddPullRequestReviewThreadInput!){addPullRequestReviewThread(input:$input){"
      .. "thread{id}}}", { input = input })
    added = (data.addPullRequestReviewThread or {}).thread
  end
  if not added then
    error("GitHub did not accept a comment on " .. (item.path or "a thread"), 0)
  end
end

--- Finish a review.
---@param review string
---@param event "COMMENT"|"APPROVE"|"REQUEST_CHANGES"
---@param body string?
function M.submit_review(review, event, body)
  ask("mutation($input:SubmitPullRequestReviewInput!){submitPullRequestReview(input:$input){pullRequestReview{id}}}",
    { input = { pullRequestReviewId = review, event = event, body = body } })
end

--- Send one comment that is not part of a review.
---@param repository CommentaryForgeRepository
---@param pull CommentaryForgePull
---@param commit string
---@param item CommentaryForgeItem
---@param answered table? The first comment of the thread that it answers
function M.submit_alone(repository, pull, commit, item, answered)
  local path = string.format("repos/%s/%s/pulls/%d/comments", repository.owner, repository.name, pull.number)
  if pull.review then
    -- GitHub would refuse it, also if it is a reply.
    error("You have an unfinished review on GitHub, which takes no other comments meanwhile. "
      .. "Stage this one and finish the review instead", 0)
  elseif answered then
    call(path .. "/" .. answered.rest_id .. "/replies", { body = item.text })
    return
  end
  local input = { body = item.text, commit_id = commit, path = item.path }
  if item.on_file then
    input.subject_type = "file"
  else
    input.line, input.side = item.last, "RIGHT"
    if item.first < item.last then
      input.start_line, input.start_side = item.first, "RIGHT"
    end
  end
  call(path, input)
end

M._parse_time = parse_time

return M
