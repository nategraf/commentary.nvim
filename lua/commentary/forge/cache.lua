--- Pull requests as last fetched, for the background process.
---
--- They are in a folder of the comment storage, which says itself that Git should
--- ignore it. Each is a file of two lines of JSON: what the pull request is, which
--- is enough to choose one, and its threads. Deleting them loses nothing: what the
--- user writes is next to that folder. Which one belongs to what is checked out is
--- for the provider to say (see commentary.forge.providers).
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

---@param storage string The comment storage of a project
---@return string
function M.directory(storage)
  return storage .. "/remote"
end

local function decode(text)
  local ok, value = pcall(vim.json.decode, text or "", { luanil = { object = true, array = true } })
  return ok and type(value) == "table" and value or nil
end

--- Read what a cached pull request is, without its threads.
---@return CommentaryForgePull?
local function read_header(path)
  local file = io.open(path, "r")
  local header = decode(file and file:read("*l"))
  if file then file:close() end
  if header and header.format == FORMAT then
    header.path = path
    return header
  end
end

--- What is cached for a project.
---@param directory string
---@return CommentaryForgePull[] headers Without threads
function M.headers(directory)
  local headers = {}
  for name in vim.uv.fs_stat(directory) and vim.fs.dir(directory) or function() end do
    local header = name:match("^[^.].*%.jsonl$") and read_header(directory .. "/" .. name)
    if header then table.insert(headers, header) end
  end
  return headers
end

--- Read a cached pull request.
---@param path string From the `path` of a header
---@return CommentaryForgePull? header Without threads
M.read = read_header

--- Read the threads of a pull request.
---@param header CommentaryForgePull From headers()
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
        title = thread.title,
        file = thread.file or "",
        line_start = thread.line_start,
        line_end = thread.line_end,
        context_lines = thread.context,
        anchor = thread.anchor,
        author = comment.author,
        timestamp = comment.timestamp,
        comment = comment.comment,
        url = comment.url,
        pending = comment.pending,
        bot = comment.bot,
        mine = comment.mine,
        verdict = comment.verdict,
        source = header.forge,
        settled = thread.resolved or nil,
        outdated = thread.outdated or nil,
        old_side = thread.old_side or nil,
      })
    end
  end
  return comments
end

local function path_for(directory, repository, pull)
  local name = table.concat({ pull.forge, repository, tostring(pull.number) }, "-"):lower():gsub("[^%w._-]", "-")
  return directory .. "/" .. name .. ".jsonl"
end

--- The cached copy of a pull request.
---@param directory string
---@param repository string Such as "owner/name"
---@param pull { forge: string, number: integer }
---@return CommentaryForgePull? header Without threads
function M.find(directory, repository, pull)
  local path = path_for(directory, repository, pull)
  return vim.uv.fs_stat(path) and read_header(path) or nil
end

--- Save a pull request.
---@param directory string
---@param repository string
---@param pull CommentaryForgePull
function M.save(directory, repository, pull)
  local header = { format = FORMAT }
  for key, value in pairs(pull) do
    if key ~= "threads" then header[key] = value end
  end
  if not vim.uv.fs_stat(directory .. "/.gitignore") then
    atomic.write(directory .. "/.gitignore", "*\n")
  end
  local path = path_for(directory, repository, pull)
  local content = vim.json.encode(header) .. "\n" .. vim.json.encode(pull.threads)
  assert(atomic.write(path, content), "Could not write " .. path)
end

return M
