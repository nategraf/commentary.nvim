--- GitHub, through its command line program `gh`, which has the user's login.
--- Everything here only reads. It waits for the answers, so it runs in the
--- background process (see commentary.forge.sync).
local M = { name = "GitHub" }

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

local function ask(query, variables)
  local ok, process = pcall(vim.system, { "gh", "api", "graphql", "--hostname", "github.com", "--input", "-" }, {
    stdin = vim.json.encode({ query = query, variables = variables }),
    env = { GH_PROMPT_DISABLED = "1", NO_COLOR = "1" },
    timeout = 60000,
  })
  if not ok then
    error("GitHub needs the program gh, from https://cli.github.com", 0)
  end
  local result = process:wait()
  local decoded, answer = pcall(vim.json.decode, result.stdout or "", { luanil = { object = true, array = true } })
  if decoded and type(answer) == "table" then
    if answer.errors and answer.errors[1] then
      error("GitHub: " .. tostring(answer.errors[1].message), 0)
    elseif answer.data then
      return answer.data
    end
  end
  local message = vim.trim(result.stderr or "")
  error("GitHub: " .. (message ~= "" and message or "no answer"), 0)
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
  local data = ask("query(" .. table.concat(declared, ",") .. "){" .. table.concat(searches, " ") .. "}", variables)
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

local comment_fields = "id body createdAt url state isMinimized minimizedReason viewerDidAuthor author{login} "
  .. "originalCommit{oid} diffHunk"

local pull_query = [[
query($owner:String!,$name:String!,$number:Int!,$after:String,$first:Boolean!){
  repository(owner:$owner,name:$name){pullRequest(number:$number){
    number title url state headRefOid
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
  }
end

--- Fetch a pull request with its review threads.
---@param repository CommentaryForgeRepository
---@param number integer
---@return CommentaryForgePull
function M.fetch(repository, number)
  local pull, after
  repeat
    local data = ask(pull_query, {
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
        threads = {},
      }
    end
    for _, thread in ipairs(page.reviewThreads.nodes) do
      local nodes, info = thread.comments.nodes, thread.comments.pageInfo
      while info.hasNextPage do
        local more = ask(comments_query, { id = thread.id, after = info.endCursor }).node.comments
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

M._parse_time = parse_time

return M
