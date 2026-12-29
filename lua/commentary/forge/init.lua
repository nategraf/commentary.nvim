--- Comments of pull requests, which others keep: they are shown here, but not
--- changed. A background process fetches them into a cache, and the usual refresh
--- of the comments reads them from there (see commentary.state).
local M = {}

local runtime = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h:h")
local running = {} ---@type table<string, vim.SystemObj> by project
local tried = {} ---@type table<string, integer> When a cached pull request was last fetched again

local function plural(count, word)
  return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

local function describe(result)
  local text = string.format("%s #%d: %s\n%s", result.forge, result.number, result.title, plural(result.open, "open thread"))
  if result.threads > result.open then
    text = text .. string.format(", %d resolved", result.threads - result.open)
  end
  return text .. ((result.new or 0) > 0 and ", " .. plural(result.new, "new comment") or "")
end

--- Read the number in "123", "#123" or the address of a pull request.
---@param text string
---@return integer?
function M.parse_number(text)
  return tonumber(text:match("^#?(%d+)$") or text:match("^https?://[^/]+/[^/]+/[^/]+/pull/(%d+)"))
end

--- Fetch the review comments of a pull request.
---@param root string Project
---@param number integer? Without it, the pull request of the checked out commit
---@param options { again: boolean? }? The pull request is shown already: only tell about new comments
function M.fetch(root, number, options)
  local quiet = (options or {}).again == true
  if running[root] then
    if not quiet then vim.notify("The review comments are being fetched already") end
    return
  end
  local on_exit = vim.schedule_wrap(function(process)
    running[root] = nil
    local ok, result = pcall(vim.json.decode, process.stdout or "")
    if not ok or type(result) ~= "table" then
      local reason = process.code == 124 and "it took too long" or vim.trim(process.stderr or "")
      result = { error = "Could not fetch the review comments: " .. reason }
    end
    if result.error then
      if not quiet then vim.notify(result.error, vim.log.levels.ERROR) end
    elseif result.choices then
      if quiet then return end
      vim.ui.select(result.choices, {
        prompt = "The checked out commit is in several pull requests:",
        format_item = function(pull) return string.format("#%d %s (%s)", pull.number, pull.title, pull.state) end,
      }, function(pull)
        if pull then M.fetch(root, pull.number) end
      end)
    else
      require("commentary.state").request_sync(function()
        if not quiet or (result.new or 0) > 0 then vim.notify(describe(result)) end
      end)
    end
  end)
  local ok, process = pcall(vim.system, { vim.v.progpath, "--headless", "--noplugin", "-u", "NONE", "-n", "-i", "NONE",
    "-l", runtime .. "/lua/commentary/worker.lua" }, {
    stdin = vim.json.encode({
      operation = "fetch", runtime = runtime, cwd = vim.fn.getcwd(), config = vim.empty_dict(), buffers = {},
      root = root, number = number, again = quiet,
    }),
    text = true,
    timeout = 180000,
  }, on_exit)
  if ok then
    running[root] = process
    if not quiet then vim.notify("Fetching review comments…") end
  else
    on_exit({ code = -1, stderr = tostring(process) })
  end
end

--- Fetch a pull request that is shown again, when that was some time ago.
---@param root string
---@param pull CommentaryForgePull
function M.keep_fresh(root, pull)
  local interval = require("commentary.config").get("forge.refresh_seconds")
  local last = math.max(pull.fetched_at, tried[pull.path] or 0)
  if interval and os.time() - last >= interval then
    tried[pull.path] = os.time()
    M.fetch(root, pull.number, { again = true })
  end
end

--- Whether comments are being fetched.
function M.is_running()
  return next(running) ~= nil
end

--- Stop fetching.
function M.cancel()
  for _, process in pairs(running) do process:kill("sigterm") end
  tried = {}
end

return M
