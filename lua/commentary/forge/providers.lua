--- The remotes that comments can come from.
---
--- A provider is a module with:
---   name                         What to call it
---   select(root, headers)        Which of its cached pull requests belongs to what is
---                                checked out, and how far away that is, from 0
---   repository(url)              The repository behind a Git remote, or nil
---   find(repository, commits)    The pull requests that have one of the commits
---   fetch(repository, number)    A pull request with its threads
--- and, to send comments, the functions for that in commentary.forge.github.
--- Errors for the user are raised as strings.
local M = {}

local cache = require("commentary.forge.cache")

M.list = { require("commentary.forge.github") }

--- The cached pull request to show in a project: the nearest one of any provider.
---@param root string
---@param directory string Of the cache
---@return CommentaryForgePull? header Without threads
---@return integer? distance
function M.select(root, directory)
  local headers = cache.headers(directory)
  local best, best_distance
  for _, provider in ipairs(M.list) do
    local header, distance = provider.select(root, vim.tbl_filter(function(item)
      return item.forge == provider.name
    end, headers))
    if header and (not best or distance < best_distance) then
      best, best_distance = header, distance
    end
  end
  return best, best_distance
end

return M
