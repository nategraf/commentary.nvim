--- An exclusive lock on a storage directory, for the short time that it takes to
--- read a thread and write it back. Never held while someone is typing.
---
--- This is flock(2) on the directory itself: no lock file appears in the project,
--- the kernel releases it when a process dies, and other programs can take part
--- with flock(1). Without flock, as on Windows, changes are still compared with
--- what is stored, but two writes in the same instant are not kept apart.
local M = {}

local available, ffi = pcall(require, "ffi")
if available then
  pcall(ffi.cdef, "int flock(int fd, int operation);")
  available = pcall(function() return ffi.C.flock end)
end
local EXCLUSIVE_NONBLOCKING, UNLOCK = 2 + 4, 8
local held = {} ---@type table<string, boolean>

M._timeout_ms = 2000

--- Run a function while holding the lock.
---@param directory string
---@param run fun(): ...
---@return boolean acquired False if another process kept the lock too long
---@return ... What `run` returned
function M.with(directory, run)
  local fd = available and not held[directory] and vim.uv.fs_open(directory, "r", 0)
  if not fd then
    return true, run()
  end
  local deadline = vim.uv.hrtime() + M._timeout_ms * 1e6
  while ffi.C.flock(fd, EXCLUSIVE_NONBLOCKING) ~= 0 do
    local busy = ffi.errno() == 11 or ffi.errno() == 35 -- EWOULDBLOCK on Linux and on macOS
    if not busy then
      -- A file system without locks
      vim.uv.fs_close(fd)
      return true, run()
    end
    if vim.uv.hrtime() > deadline then
      vim.uv.fs_close(fd)
      return false
    end
    vim.uv.sleep(5)
  end
  held[directory] = true
  local result = vim.F.pack_len(pcall(run))
  held[directory] = nil
  ffi.C.flock(fd, UNLOCK)
  vim.uv.fs_close(fd)
  if not result[1] then
    error(result[2], 0)
  end
  return true, unpack(result, 2, result.n)
end

return M
