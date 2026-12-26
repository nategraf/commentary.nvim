local M = {}

--- The whole contents of a file.
---@param path string
---@return string? content Nil when there is no such file
function M.read(path)
  local file, err, code = io.open(path, "rb")
  if not file then
    if code == 2 then return nil end
    error("Cannot read review file " .. path .. ": " .. tostring(err))
  end
  local content, read_err = file:read("*a")
  file:close()
  if not content then error("Cannot read review file " .. path .. ": " .. tostring(read_err)) end
  return content
end

--- Replace a review file without exposing truncated/partially written contents.
--- Callers that read it first hold commentary.storage.lock. `expected` catches
--- programs that do not use the lock, up to the moment before the replacement.
---@param path string
---@param content string
---@param expected string? Do nothing when the file has other contents by now
---@return boolean written
---@return "changed"|nil reason
function M.write(path, content, expected)
  local uv = vim.uv
  local fd, temporary, changed
  local ok, err = pcall(function()
    local stat, stat_err, code = uv.fs_lstat(path)
    if not stat and code ~= "ENOENT" then error(stat_err) end
    if stat and stat.type ~= "file" then error("Destination is not a regular file") end
    local dir = vim.fs.dirname(path)
    vim.fn.mkdir(dir, "p")
    local open_err
    fd, open_err = uv.fs_mkstemp(dir .. "/.commentary-write-XXXXXX")
    assert(fd, open_err)
    temporary = open_err
    if stat then assert(uv.fs_fchmod(fd, bit.band(stat.mode, 511))) end
    local offset = 0
    while offset < #content do
      local written, write_err = uv.fs_write(fd, content:sub(offset + 1), offset)
      assert(written and written > 0, write_err or "Short write")
      offset = offset + written
    end
    assert(uv.fs_fsync(fd))
    local closed, close_err = uv.fs_close(fd)
    fd = nil
    assert(closed, close_err)
    if expected and M.read(path) ~= expected then
      changed = true
      return
    end
    assert(uv.fs_rename(temporary, path))
    temporary = nil
  end)
  if fd then uv.fs_close(fd) end
  if temporary then uv.fs_unlink(temporary) end
  if not ok then vim.notify("Could not save review file " .. path .. ": " .. tostring(err), vim.log.levels.ERROR) end
  return ok and not changed, changed and "changed" or nil
end

--- Claim a path that does not exist yet by creating it empty. Only one caller
--- can claim a path, even when several Neovim processes share the directory.
---@param path string
---@return boolean claimed False when something already exists there
function M.claim(path)
  -- 0600, the mode M.write gives a new file
  local fd, err, code = vim.uv.fs_open(path, "wx", 384)
  if fd then
    vim.uv.fs_close(fd)
    return true
  end
  if code == "EEXIST" then return false end
  error("Cannot create review file " .. path .. ": " .. tostring(err))
end

return M
