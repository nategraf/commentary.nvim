--- Tells by commits which cached pull request belongs to what is checked out. It is for
--- providers whose pull requests consist of commits.
local M = {}

local function git(root, ...)
  local result = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  return result.code == 0 and result.stdout or ""
end

--- The checked out commit.
---@param root string
---@return string?
local function head_of(root)
  local commit = vim.trim(git(root, "rev-parse", "--verify", "-q", "HEAD"))
  return commit ~= "" and commit or nil
end

--- The checked out commit, and those below it that the default branch of a
--- remote does not have.
---@param root string
---@return string[]
function M.list(root)
  local commits = vim.split(git(root, "rev-list", "--first-parent", "--max-count=20", "HEAD",
    "--not", "--glob=refs/remotes/*/HEAD"), "\n", { trimempty = true })
  return #commits > 0 and commits or { head_of(root) }
end

--- The pull request with the nearest commit, and preferably one that ends there. One
--- that the user asked for at this commit goes first.
---@param root string
---@param headers CommentaryForgePull[]
---@return CommentaryForgePull? header
---@return integer? distance How many commits are above it, from 0
function M.select(root, headers)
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
  local head = #headers > 0 and head_of(root)
  if not head then
    return nil
  end
  local best = choose(1, head)
  if best then
    return best, 0
  end
  -- Only now, as this takes longer in a large repository
  for index, commit in ipairs(M.list(root)) do
    best = choose(index, commit)
    if best then
      return best, index - 1
    end
  end
end

--- Keep showing a pull request at commits that are not in it any more, and where the
--- user asked for it.
---@param pull CommentaryForgePull As just fetched
---@param previous CommentaryForgePull? As it was cached
function M.remember(pull, previous)
  previous = previous or { commits = {} }
  local function merge(limit, excluded, ...)
    local commits = {}
    for _, commit in ipairs(vim.iter({ ... }):flatten():totable()) do
      if #commits < limit and not vim.list_contains(excluded, commit) and not vim.list_contains(commits, commit) then
        table.insert(commits, commit)
      end
    end
    return commits
  end
  pull.former = merge(500, pull.commits, previous.commits, previous.former or {})
  pull.asked = merge(20, {}, pull.asked or {}, previous.asked or {})
end

return M
