-- In place of gh: a pull request that keeps what is sent to it, in state.json of the
-- current directory. `fail` = { at = N, after = bool } breaks the Nth change, before
-- or after it is made. Run with nvim -l.
local arguments = _G.arg
local path = arguments[2]
local request = vim.json.decode(io.read("*a"))
local function load() return vim.json.decode(table.concat(vim.fn.readfile("state.json"), "\n"), { luanil = { object = true, array = true } }) end
local state = load()

local function finish(answer, code)
  vim.fn.writefile({ vim.json.encode(state) }, "state.json")
  io.stdout:write(vim.json.encode(answer))
  os.exit(code or 0)
end

local function broken()
  io.stderr:write("connection lost")
  vim.fn.writefile({ vim.json.encode(state) }, "state.json")
  os.exit(1)
end

local function change(name, input, apply)
  state.changes = state.changes or {}
  table.insert(state.changes, { name = name, input = input })
  local fail = state.fail and state.fail.at == #state.changes and state.fail
  if fail and not fail.after then broken() end
  local answer = apply()
  if fail then broken() end
  return answer
end

local function refuse(message)
  finish({ errors = { { message = message } } }, 1)
end

local count = 0
local function comment(body, pending)
  count = #vim.json.encode(state)
  return { id = "N" .. count .. #body, fullDatabaseId = tostring(count), body = body, createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    url = "u", state = pending and "PENDING" or "SUBMITTED", isMinimized = false, viewerDidAuthor = true,
    author = { login = "me" }, originalCommit = { oid = state.head }, diffHunk = "" }
end

local function add_thread(input, pending)
  if input.line and input.path == "file.txt" and (input.line > state.last or input.line < state.first) then
    refuse("Line must be part of the diff")
  end
  table.insert(state.threads, {
    id = "NT" .. #state.threads, isResolved = false, isOutdated = false, path = input.path, line = input.line,
    originalLine = input.line, startLine = input.startLine, originalStartLine = input.startLine, diffSide = "RIGHT",
    subjectType = input.line and "LINE" or "FILE",
    comments = { pageInfo = { hasNextPage = false }, nodes = { comment(input.body, pending) } },
  })
end

local function submit(event, body)
  for _, thread in ipairs(state.threads) do
    for _, item in ipairs(thread.comments.nodes) do item.state = "SUBMITTED" end
  end
  state.review = nil
  state.submitted = { event = event, body = body }
end

if path ~= "graphql" then
  finish(change(path, request, function()
    if state.review then
      state.fail = nil
      finish({ message = "Validation Failed", errors = { "user_id can only have one pending review per pull request" } }, 1)
    end
    local answered = path:match("/comments/(.+)/replies$")
    if answered then
      for _, thread in ipairs(state.threads) do
        if thread.comments.nodes[1].fullDatabaseId == answered then
          table.insert(thread.comments.nodes, comment(request.body))
        end
      end
    else
      add_thread({ path = request.path, line = request.line, startLine = request.start_line, body = request.body })
    end
    return { id = 1 }
  end))
end

local query, input = request.query, request.variables.input
if query:find("addPullRequestReview(input", 1, true) then
  finish(change("start", input, function()
    if state.review then refuse("User can only have one pending review per pull request") end
    for _, thread in ipairs(input.threads or {}) do add_thread(thread, true) end
    state.review = { id = "R", viewerDidAuthor = true, commit = { oid = input.commitOID } }
    if input.event then submit(input.event, input.body) end
    return { data = { addPullRequestReview = { pullRequestReview = { id = "R" } } } }
  end))
elseif query:find("addPullRequestReviewThreadReply", 1, true) then
  finish(change("reply", input, function()
    for _, thread in ipairs(state.threads) do
      if thread.id == input.pullRequestReviewThreadId then table.insert(thread.comments.nodes, comment(input.body, true)) end
    end
    return { data = { addPullRequestReviewThreadReply = { comment = { id = "x" } } } }
  end))
elseif query:find("addPullRequestReviewThread", 1, true) then
  finish(change("thread", input, function()
    add_thread(input, true)
    return { data = { addPullRequestReviewThread = { thread = { id = "x" } } } }
  end))
elseif query:find("submitPullRequestReview", 1, true) then
  finish(change("submit", input, function()
    submit(input.event, input.body)
    return { data = { submitPullRequestReview = { pullRequestReview = { id = "R" } } } }
  end))
end
if state.fail_reads and state.fail_reads > 0 then
  state.fail_reads = state.fail_reads - 1
  finish({ errors = { { message = "Something went wrong" } } }, 1)
end
-- `lag` reads after a change do not have its threads yet.
local threads = state.threads
if state.lag and state.lag > 0 and state.changes then
  state.lag = state.lag - 1
  threads = vim.list_slice(threads, 1, 1)
end
finish({ data = { repository = { pullRequest = {
  number = 7, id = "PR", title = "Change lines", url = "https://github.com/o/r/pull/7", state = "OPEN",
  headRefOid = state.head, baseRefOid = state.base, baseRefName = "main", viewerDidAuthor = state.own or false,
  commits = { nodes = vim.tbl_map(function(oid) return { commit = { oid = oid } } end, state.commits) },
  reviews = { nodes = { state.review } },
  body = "", createdAt = "2026-12-16T11:00:00Z", author = { login = "octocat" },
  comments = { pageInfo = { hasNextPage = false }, nodes = {} },
  summaries = { pageInfo = { hasNextPage = false }, nodes = {} },
  reviewThreads = { pageInfo = { hasNextPage = false }, nodes = threads },
} } } })
