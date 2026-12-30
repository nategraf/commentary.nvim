--- Which project a file belongs to, and where the comments of a project are.
---
--- A workspace is a project root with its own comment storage. With a relative
--- storage directory, each Git repository is a workspace, so the comments on a
--- file are the same from wherever Neovim was started. Memory storage and an
--- absolute storage directory hold the comments of every project in one place:
--- then there is one workspace, the project of the current directory.
local M = {}

local config = require("commentary.config")
local utils = require("commentary.utils")

---@class CommentaryWorkspace
---@field root string Project root, which the paths of its comments start from
---@field storage table Storage backend that holds its comments
---@field known table<string, table>? Comments already reported, by ID; nil until the first load
---@field snapshot table[]? Comments with their current locations, from the last background lookup
---@field sources table<string, table>? The stored comments that the snapshot is from, by ID
---@field threads table<string, { id: string, version: string, comments: table[] }>? As last read by the worker
---@field remote { version: string, pull: CommentaryForgePull, comments: table[], snapshot: table[] }? Comments from a
--- forge, as cached, and with their current locations
---@field evidence table? Recovered history of its comments

local function file_backend()
  return config.get("comment.storage.backend") == "file"
end

--- Whether one storage holds the comments of every project.
---@return boolean
function M.shared()
  return not file_backend() or utils.is_absolute(vim.fn.expand(config.get("comment.storage.file.dir")))
end

--- The project whose storage holds the comments on a file. A file outside any
--- repository belongs to the project of the current directory.
---@param path string Absolute path of the file
---@return string root
function M.root_for(path)
  if M.shared() or path == "" or path:match("^%a[%w+.-]+://") then
    return utils.get_project_root()
  end
  return utils.find_git_root(path) or utils.get_project_root()
end

--- The project of the file or Overview page in a buffer, or of the current directory
--- when it is neither.
---@param bufnr integer
---@return string root
function M.root_for_buffer(bufnr)
  local page_root = vim.b[bufnr].commentary_root
  if page_root then return page_root end
  local name = vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) or ""
  return M.root_for(name)
end

--- Projects in use: the one of the current directory first, then those of the
--- open files and pages.
---@return string[] roots
function M.roots()
  local roots = { utils.get_project_root() }
  if M.shared() then
    return roots
  end
  local seen = { [roots[1]] = true }
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local file, page = vim.bo[bufnr].buftype == "", vim.b[bufnr].commentary_root ~= nil
    if (file and vim.bo[bufnr].buflisted) or ((file or page) and #vim.fn.win_findbuf(bufnr) > 0) then
      local root = M.root_for_buffer(bufnr)
      if not seen[root] then
        seen[root] = true
        table.insert(roots, root)
      end
    end
  end
  return roots
end

--- Where the comments from elsewhere are cached for a project.
---@param root string
---@return string
function M.remote_directory(root)
  return require("commentary.forge.cache").directory(utils.get_storage_dir(config.get("comment.storage.file.dir"), root))
end

--- Open the storage of a project.
---@param root string
---@return CommentaryWorkspace
function M.open(root)
  local storage
  if file_backend() then
    storage = require("commentary.storage.file").open(utils.get_storage_dir(config.get("comment.storage.file.dir"), root))
    storage.reload()
  else
    storage = require("commentary.storage.memory")
  end
  storage.init()
  return { root = root, storage = storage }
end

return M
