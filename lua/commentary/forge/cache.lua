--- Pull requests as last fetched, for the background process.
---
--- They are in the Git directory, so all worktrees share them and nobody commits
--- them. Each is a file of two lines of JSON: what the pull request is, which is
--- enough to choose one, and its threads. Deleting them loses nothing: what the
--- user writes is in the comment storage.
local M = {}

local atomic = require("commentary.storage.atomic")

local FORMAT = 1

---@class CommentaryForgePull
---@field number integer
---@field title string
---@field url string
---@field state "open"|"closed"|"merged"
---@field head string Its newest commit
---@field commits string[]
---@field threads table[]?
---@field forge string? Name of the provider
---@field former string[]? Commits that it had before it was rewritten
---@field asked string[]? Commits at which the user asked for this pull request
---@field fetched_at integer?
---@field path string? File that it is cached in

local function read_line(path, format)
  local file = io.open(path, "r")
  local text = file and file:read(format)
  if file then file:close() end
  return text
end

--- The Git directory that the worktrees of a repository share.
---@param root string
---@return string?
local function common_directory(root)
  local git = root .. "/.git"
  local stat = vim.uv.fs_stat(git)
  if stat and stat.type == "file" then
    git = (read_line(git, "*l") or ""):match("^gitdir: (.+)$")
    git = git and (git:match("^/") and git or root .. "/" .. git)
    stat = git and vim.uv.fs_stat(git)
  end
  if not stat then
    return nil
  end
  local shared = read_line(git .. "/commondir", "*l")
  return vim.fs.normalize(shared and (shared:match("^/") and shared or git .. "/" .. shared) or git)
end

---@param root string
---@return string?
function M.directory(root)
  local git = common_directory(root)
  return git and git .. "/commentary"
end

--- The checked out commit.
---@param root string
---@return string?
function M.head(root)
  local result = vim.system({ "git", "-C", root, "rev-parse", "--verify", "-q", "HEAD" }, { text = true }):wait()
  return result.code == 0 and vim.trim(result.stdout) or nil
end

--- The checked out commit, and those below it that the default branch of a
--- remote does not have.
---@param root string
---@return string[]
function M.commits(root)
  local result = vim.system({ "git", "-C", root, "rev-list", "--first-parent", "--max-count=20", "HEAD",
    "--not", "--glob=refs/remotes/*/HEAD" }, { text = true }):wait()
  local commits = result.code == 0 and vim.split(result.stdout, "\n", { trimempty = true }) or {}
  return #commits > 0 and commits or { M.head(root) }
end

local function decode(text)
  local ok, value = pcall(vim.json.decode, text or "", { luanil = { object = true, array = true } })
  return ok and type(value) == "table" and value or nil
end

--- Read what a cached pull request is, without its threads.
---@return CommentaryForgePull?
local function read_header(path)
  local header = decode(read_line(path, "*l"))
  if header and header.format == FORMAT then
    header.path = path
    return header
  end
end

--- The cached pull request that the checked out commit belongs to: the one with
--- the nearest commit, and preferably one that ends there. One that the user asked
--- for at this commit goes first.
---@param root string
---@return CommentaryForgePull? header Without threads
---@return integer? distance How many commits are above it, from 0
function M.select(root)
  local directory = M.directory(root)
  if not directory or not vim.uv.fs_stat(directory) then
    return nil
  end
  local headers = {}
  for name in vim.fs.dir(directory) do
    local header = name:match("^[^.].*%.jsonl$") and read_header(directory .. "/" .. name)
    if header then table.insert(headers, header) end
  end
  if #headers == 0 then
    return nil
  end
  local function choose(index, commit)
    local best, best_rank
    for _, header in ipairs(headers) do
      local rank = index == 1 and vim.list_contains(header.asked, commit) and 3
        or (index == 1 or header.state == "open")
          and (header.head == commit and 2 or vim.list_contains(header.commits, commit) and 1
            or vim.list_contains(header.former or {}, commit) and 0.5)
      if rank and (not best or rank > best_rank or (rank == best_rank and header.fetched_at > best.fetched_at)) then
        best, best_rank = header, rank
      end
    end
    return best
  end
  local head = M.head(root)
  local best = head and choose(1, head)
  if best then
    return best, 0
  end
  -- Only now, as this takes longer in a large repository
  for index, commit in ipairs(head and M.commits(root) or {}) do
    best = choose(index, commit)
    if best then
      return best, index - 1
    end
  end
end

--- Read a cached pull request.
---@param path string From the `path` of a header
---@return CommentaryForgePull? header Without threads
M.read = read_header

--- Read the threads of a pull request.
---@param header CommentaryForgePull From select()
---@return table[]
function M.threads(header)
  local text = atomic.read(header.path) or ""
  return decode(text:match("\n(.*)$")) or {}
end

--- What identifies the contents of a cached pull request.
function M.version(header)
  local stat = vim.uv.fs_stat(header.path)
  return stat and table.concat({ header.path, stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, "-")
end

--- The comments of threads, in the form of those from a comment storage.
---@param header CommentaryForgePull
---@param threads table[]
---@return table[]
function M.comments(header, threads)
  local comments = {}
  for _, thread in ipairs(threads) do
    for index, comment in ipairs(thread.comments) do
      table.insert(comments, {
        id = comment.id,
        thread_id = thread.id,
        parent_id = index > 1 and thread.comments[1].id or nil,
        scope = thread.scope,
        file = thread.file,
        line_start = thread.line_start,
        line_end = thread.line_end,
        context_lines = thread.context,
        anchor = thread.anchor,
        author = comment.author,
        timestamp = comment.timestamp,
        comment = comment.comment,
        url = comment.url,
        pending = comment.pending,
        source = header.forge,
        settled = thread.resolved or nil,
        outdated = thread.outdated or nil,
        old_side = thread.old_side or nil,
      })
    end
  end
  return comments
end

local function path_for(root, repository, pull)
  local directory = assert(M.directory(root), "This project has no Git repository")
  local name = table.concat({ pull.forge, repository, tostring(pull.number) }, "-"):lower():gsub("[^%w._-]", "-")
  return directory .. "/" .. name .. ".jsonl"
end

--- The cached copy of a pull request.
---@param root string
---@param repository string Such as "owner/name"
---@param pull { forge: string, number: integer }
---@return CommentaryForgePull? header Without threads
function M.find(root, repository, pull)
  local path = path_for(root, repository, pull)
  return vim.uv.fs_stat(path) and read_header(path) or nil
end

--- Save a pull request.
---@param root string
---@param repository string
---@param pull CommentaryForgePull
function M.save(root, repository, pull)
  local previous = M.find(root, repository, pull)
  local header = { format = FORMAT, asked = {} }
  for key, value in pairs(pull) do
    if key ~= "threads" and key ~= "asked" then header[key] = value end
  end
  -- Keep showing it at commits that are not in it any more.
  header.former = {}
  for _, commit in ipairs(previous and vim.list_extend(vim.list_extend({}, previous.commits), previous.former or {}) or {}) do
    if #header.former < 500 and not vim.list_contains(pull.commits, commit)
      and not vim.list_contains(header.former, commit) then
      table.insert(header.former, commit)
    end
  end
  for _, commit in ipairs(vim.list_extend(vim.list_extend({}, pull.asked), previous and previous.asked or {})) do
    if #header.asked < 20 and not vim.list_contains(header.asked, commit) then
      table.insert(header.asked, commit)
    end
  end
  local path = path_for(root, repository, pull)
  local content = vim.json.encode(header) .. "\n" .. vim.json.encode(pull.threads)
  assert(atomic.write(path, content), "Could not write " .. path)
end

return M
