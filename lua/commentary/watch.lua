local M = {}
local watches = {} ---@type table<string, { handle: uv.uv_fs_event_t? }> by storage directory

local function close(watch)
  if watch.handle then
    watch.handle:stop()
    watch.handle:close()
    watch.handle = nil
  end
end

--- Stop watching every directory.
function M.stop()
  for _, watch in pairs(watches) do close(watch) end
  watches = {}
end

--- Watch a storage directory, or its nearest existing parent until created.
--- A nonrecursive watch is enough: each thread is one immediate Markdown file.
function M.start(directory, callback)
  directory = vim.fs.normalize(vim.fn.fnamemodify(directory, ":p"))
  if watches[directory] then close(watches[directory]) end
  local watch = {}
  watches[directory] = watch
  local parent = directory
  while not vim.uv.fs_stat(parent) do
    local next_parent = vim.fs.dirname(parent)
    if not next_parent or next_parent == parent then return end
    parent = next_parent
  end
  local queued = false
  watch.handle = vim.uv.new_fs_event()
  local ok = watch.handle:start(parent, {}, function(err, filename)
    if err or watches[directory] ~= watch then return end
    if parent ~= directory and filename then
      local expected = directory:sub(#parent + 2):match("^[^/]+")
      if filename ~= expected then return end
    elseif filename and not filename:match("%.md$") and vim.uv.fs_stat(directory) then
      return
    end
    if queued then return end
    queued = true
    vim.schedule(function()
      vim.defer_fn(function()
        if watches[directory] ~= watch then return end
        M.start(directory, callback)
        callback()
      end, 60)
    end)
  end)
  if not ok then close(watch) end
end

--- Watch exactly these directories, keeping the watches that already run.
---@param directories string[]
---@param callback fun()
function M.set(directories, callback)
  local wanted = {}
  for _, directory in ipairs(directories) do
    directory = vim.fs.normalize(vim.fn.fnamemodify(directory, ":p"))
    wanted[directory] = true
    if not watches[directory] or not watches[directory].handle then M.start(directory, callback) end
  end
  for directory, watch in pairs(watches) do
    if not wanted[directory] then
      close(watch)
      watches[directory] = nil
    end
  end
end

--- Whether every storage directory in use is watched.
function M.active()
  for _, watch in pairs(watches) do
    if not watch.handle then return false end
  end
  return next(watches) ~= nil
end

return M
