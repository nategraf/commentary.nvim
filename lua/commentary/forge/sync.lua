--- Fetches the review threads of a pull request into the cache. This waits for
--- the network and for Git, so only the background process does it.
local M = {}

local cache = require("commentary.forge.cache")
local commits_of = require("commentary.forge.commits")
local providers = require("commentary.forge.providers")

--- Run Git and return what it prints, or nil if it fails.
local function git(root, args, input)
  local command = vim.list_extend({ "git", "-C", root }, args)
  local result = vim.system(command, { stdin = input, env = { GIT_NO_LAZY_FETCH = "1" } }):wait()
  return result.code == 0 and result.stdout or nil
end

--- The repository that pull requests are made to. In a clone of a fork that is
--- the one chosen with `gh repo set-default`, or else the remote "upstream".
---@param root string
---@return table? provider
---@return table? repository
---@return string? remote
local function find_repository(root)
  local remotes, order = {}, {}
  for name, url in (git(root, { "remote", "-v" }) or ""):gmatch("([^\t\n]+)\t(%S+) %(fetch%)") do
    remotes[name] = url
    table.insert(order, name)
  end
  local chosen = (git(root, { "config", "--get-regexp", "^remote\\..*\\.gh-resolved$" }) or "")
    :match("remote%.(.-)%.gh%-resolved base")
  for _, name in ipairs(vim.list_extend({ chosen or "upstream", "upstream", "origin" }, order)) do
    for _, provider in ipairs(remotes[name] and providers.list or {}) do
      local repository = provider.repository(remotes[name])
      if repository then
        return provider, repository, name
      end
    end
  end
end

--- Read files from Git, all with one process.
---@param names string[] Such as "commit:path"
---@return table<string, { oid: string, lines: string[] }> files Those that this clone has
local function read_files(root, names)
  local files = {}
  names = vim.tbl_filter(function(name) return not name:find("\n", 1, true) end, names)
  if #names == 0 then
    return files
  end
  local output = git(root, { "cat-file", "--batch" }, table.concat(names, "\n") .. "\n") or ""
  local position = 1
  for _, name in ipairs(names) do
    local finish = output:find("\n", position, true)
    if not finish then break end
    local oid, kind, size = output:sub(position, finish - 1):match("^(%x+) (%a+) (%d+)$")
    position = finish + 1
    if oid then
      if kind == "blob" then
        files[name] = { oid = oid, lines = vim.split(output:sub(position, position + size - 1), "\n", { plain = true }) }
      end
      position = position + size + 1
    end
  end
  return files
end

--- The lines of one side of a diff hunk, which ends at the commented line.
local function hunk_lines(hunk, old_side)
  local lines = {}
  for _, line in ipairs(vim.split(hunk or "", "\n", { plain = true })) do
    local kind = line:sub(1, 1)
    if kind == " " or kind == (old_side and "-" or "+") then
      table.insert(lines, line:sub(2))
    end
  end
  return lines
end

local function trim_return(line)
  return (line:gsub("\r$", ""))
end

--- Work out what each thread is about, like for a comment that is made here. The
--- forge tells lines of certain commits, which this clone may not have. Then the
--- text in the diff has to do.
---@param root string
---@param pull CommentaryForgePull
local function anchor_threads(root, pull)
  local on_code = vim.tbl_filter(function(thread) return thread.scope ~= "topic" end, pull.threads)
  local wanted, names = {}, {}
  local function places(thread)
    local result = {}
    local function add(range, commit)
      if range and commit then
        table.insert(result, { range = range, commit = commit, name = commit .. ":" .. thread.path })
      end
    end
    -- An outdated thread is about code that is not in the newest commit.
    if not thread.outdated then add(thread.current, pull.head) end
    add(thread.original, thread.original_commit)
    return result
  end
  for _, thread in ipairs(on_code) do
    for _, place in ipairs(thread.old_side and {} or places(thread)) do
      if not wanted[place.name] then
        wanted[place.name] = true
        table.insert(names, place.name)
      end
    end
  end
  local files = read_files(root, names)

  for _, thread in ipairs(on_code) do
    local range = not thread.outdated and thread.current or thread.original or thread.current
    local placed = { version = 1, path = thread.path }
    thread.file = thread.path
    if thread.on_file or not range then
      thread.scope = "file"
      placed.base_commit = files[pull.head .. ":" .. thread.path] and pull.head or nil
    else
      thread.line_start, thread.line_end = range.first, range.last
      local lines = hunk_lines(thread.hunk, thread.old_side)
      local count = range.last - range.first + 1
      for _, place in ipairs(thread.old_side and {} or places(thread)) do
        local file, first, last = files[place.name], place.range.first, place.range.last
        local text = file and file.lines[last]
        -- The diff shows the commented line, so check that this is the one.
        if text and (#lines == 0 or trim_return(text) == trim_return(lines[#lines])) then
          placed.base_commit, placed.base_blob = place.commit, file.oid
          placed.base_line_start, placed.base_line_end = first, last
          placed.selected = vim.list_slice(file.lines, first, last)
          placed.before = vim.list_slice(file.lines, math.max(1, first - 3), first - 1)
          placed.after = vim.list_slice(file.lines, last + 1, math.min(#file.lines, last + 3))
          break
        end
      end
      if not placed.selected then
        local first = math.max(1, #lines - count + 1)
        placed.selected = vim.list_slice(lines, first)
        placed.before = vim.list_slice(lines, math.max(1, first - 3), first - 1)
        placed.after = {}
      end
      thread.context = placed.selected
    end
    thread.anchor = placed
    for _, field in ipairs({ "path", "on_file", "current", "original", "original_commit", "hunk" }) do
      thread[field] = nil
    end
  end
end

--- The repository that pull requests are made to, or an error for the user.
---@param root string
---@return table provider
---@return table repository
---@return string remote
function M.require_repository(root)
  local provider, repository, remote = find_repository(root)
  if not provider or not repository then
    error("No remote of this repository is on GitHub", 0)
  end
  return provider, repository, remote
end

--- Fetch a certain pull request and save it.
---@param request table From commentary.forge: `root`, and `cache`, the directory to save it in
---@param asked string[] Commits at which the user asked for it
---@return CommentaryForgePull pull With its threads as they are in the cache
function M.update(request, provider, repository, number, asked)
  local pull = provider.fetch(repository, number)
  pull.forge = provider.name
  pull.asked = asked
  pull.fetched_at = os.time()
  anchor_threads(request.root, pull)
  local name = repository.owner .. "/" .. repository.name
  commits_of.remember(pull, cache.find(request.cache, name, pull))
  cache.save(request.cache, name, pull)
  return pull
end

--- Fetch a pull request, and tell what is new.
---@param request table From commentary.forge: `root`, `cache`, and
---  `number`: without it, the one that the checked out commit belongs to
---  `again`: it is shown already, so this is not about which one to show
---@return table result Its `number`, `title` and so on, with counts; or `choices`, when it can be several
function M.fetch(request)
  local root, number = request.root, request.number
  local provider, repository = M.require_repository(root)
  local commits = commits_of.list(root)
  if #commits == 0 then
    error("This repository has no commits", 0)
  end
  local asked = number ~= nil and not request.again
  if not number then
    local known, distance = providers.select(root, request.cache)
    if known and distance == 0 and known.forge == provider.name then
      number = known.number
    else
      local found = provider.find(repository, commits)
      if #found > 1 then
        return { choices = found }
      elseif not found[1] then
        error("No pull request on " .. provider.name .. " has the checked out commit. Name one: "
          .. ":CommentaryFetch {number}", 0)
      end
      number = found[1].number
    end
  end

  local old = cache.find(request.cache, repository.owner .. "/" .. repository.name, { forge = provider.name, number = number })
  local old_threads = old and cache.threads(old) or {}
  local pull = M.update(request, provider, repository, number, asked and { commits[1] } or {})

  local result = { forge = pull.forge, number = pull.number, title = pull.title, threads = 0, open = 0, general = 0 }
  local seen, had_discussion = {}, false
  for _, thread in ipairs(old_threads) do
    had_discussion = had_discussion or thread.scope == "topic"
    for _, comment in ipairs(thread.comments) do seen[comment.id] = true end
  end
  result.new = old and 0 or nil
  if old and old.head ~= pull.head then
    result.moved = vim.list_contains(pull.commits, old.head) and "It has new commits" or "Its commits were rewritten"
  end
  for _, thread in ipairs(pull.threads) do
    local topic = thread.scope == "topic"
    if topic then
      result.general = #thread.comments
    else
      result.threads = result.threads + 1
      result.open = result.open + (thread.resolved and 0 or 1)
    end
    for _, comment in ipairs(thread.comments) do
      -- A cache from before discussions were fetched does not tell what is new there.
      if old and (had_discussion or old.author or not topic) and not seen[comment.id] and not comment.mine then result.new = result.new + 1 end
    end
  end
  return result
end

M.git = git
M.read_files = read_files

return M
