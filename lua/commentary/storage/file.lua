local M = {}

local utils = require("commentary.utils")
local atomic = require("commentary.storage.atomic")
local edits = require("commentary.storage.edits")
local lock = require("commentary.storage.lock")

local stores = {} ---@type table<string, table> directory -> storage

--- Parse a comment ID from its filename.
---@param filename string
---@return string? id
local function parse_id(filename)
  return filename:match("^(.+)%.md$")
end

--- Claim a new file named after the current time. Names only go down to the
--- millisecond, so a comment that finds its name taken gets a number after it.
---@param dir string
---@return string filename
local function claim_new_filename(dir)
  local base = parse_id(utils.generate_auto_save_filename())
  local filename = base .. ".md"
  local suffix = 1
  while not atomic.claim(dir .. "/" .. filename) do
    suffix = suffix + 1
    filename = base .. "-" .. suffix .. ".md"
  end
  return filename
end

-- Below the header of a comment: <!-- commentary: {"id":"3f9ac210"} -->
local metadata_pattern = "^<!%-%- commentary: ({.*}) %-%->%s*$"

-- Comment texts can contain lines that look like the header of a comment or like
-- its metadata. Those get a backslash.
local function is_structure(line)
  return line:match("^\\*### ") ~= nil or line:match("^\\*<!%-%- commentary: ") ~= nil
end

local function escape(line)
  return is_structure(line) and "\\" .. line or line
end

local function unescape(line)
  return line:sub(1, 1) == "\\" and is_structure(line) and line:sub(2) or line
end

-- Frontmatter with a meaning here. Other fields are kept as they are.
local known_fields = {
  scope = true,
  file = true,
  line_start = true,
  line_end = true,
  anchor = true,
  time = true,
  author = true,
  thread_id = true,
}

local function parse_time(text)
  local year, month, day, hour, min, sec = (text or ""):match("(%d+)%-(%d+)%-(%d+) (%d+):(%d+):(%d+)")
  return year
    and os.time({
      year = tonumber(year),
      month = tonumber(month),
      day = tonumber(day),
      hour = tonumber(hour),
      min = tonumber(min),
      sec = tonumber(sec),
    })
end

-- The part of a reply's ID that is stored with it. The rest is the ID of the
-- thread, which is the name of the file.
local function reply_key(id)
  return id:match("_comment_([%w-]+)$")
end

local function new_reply_id(root_id)
  local bytes = { assert(vim.uv.random(4)):byte(1, -1) }
  return root_id .. "_comment_" .. string.format(("%02x"):rep(#bytes), unpack(bytes))
end

--- Give the replies of a thread their IDs. Replies without one, from an older
--- version or another program, are known by their position until the thread is
--- next written, which stores that ID. So is the second of two with the same ID.
local function identify(comments, base_id)
  local taken = {}
  for index = 2, #comments do
    local key = (comments[index].metadata or {}).id
    if type(key) == "string" and key:match("^[%w-]+$") and not taken[key] then
      taken[key] = comments[index]
      comments[index].id = base_id .. "_comment_" .. key
    end
  end
  for index = 2, #comments do
    if not comments[index].id then
      local key = tostring(index - 1)
      while taken[key] do key = key .. "x" end
      taken[key] = comments[index]
      comments[index].id = base_id .. "_comment_" .. key
    end
  end
end

--- Parse the comments of a thread.
---@param content string
---@param filename string
---@return table[] comments
local function parse_comment_from_file(content, filename)
  local base_id = parse_id(filename)
  if not base_id then
    return {}
  end

  local lines = vim.split(content, "\n", { plain = true })
  local frontmatter, extra, index = {}, {}, 1
  if lines[1] == "---" then
    index = 2
    while lines[index] and lines[index] ~= "---" do
      local key, value = lines[index]:match("^([^:]+):%s*(.+)$")
      if key then
        frontmatter[key] = value
        if not known_fields[key] then
          table.insert(extra, lines[index])
        end
      end
      index = index + 1
    end
    index = index + 1
  end

  local anchor
  if frontmatter.anchor then
    local ok, decoded = pcall(vim.json.decode, frontmatter.anchor)
    -- Preserve malformed metadata as such. Treating it as a legacy anchor would
    -- silently attach the comment to its stale line.
    anchor = ok and type(decoded) == "table" and decoded or frontmatter.anchor
  end

  -- Without lines, the comment is about the file.
  local scope = frontmatter.scope
  if not scope and not frontmatter.line_start and not frontmatter.line_end then
    scope = "file"
  end
  local has_lines = scope ~= "file" and scope ~= "topic"

  -- The commented lines, in a fence longer than any inside them.
  local context_lines, fence = {}, nil
  while lines[index] and (fence or not (lines[index] == "## Comments" or lines[index] == "## Comment Thread")) do
    local line = lines[index]
    if fence and line == fence then
      fence = nil
    elseif fence then
      table.insert(context_lines, line)
    else
      fence = line:match("^(```+)")
    end
    index = index + 1
  end

  local comments, current, text = {}, nil, {}
  local function finish()
    if current and #text > 0 then
      -- The last separator belongs to the file, not to the text.
      current.comment = vim.trim(table.concat(vim.tbl_map(unescape, text), "\n"))
      table.insert(comments, current)
    end
    text = {}
  end
  -- A header is the first line after the section title or a separator, or any
  -- line with a time, for files written by hand.
  local expects_header = true
  for position = index + 1, #lines do
    local line = lines[position]
    local author, time = line:match("^### (.+) %- (.+)$")
    if line:match("^### ") and (expects_header or parse_time(time)) then
      if text[#text] == "" and text[#text - 1] == "---" then
        text = vim.list_slice(text, 1, #text - 2)
      end
      finish()
      current = {
        id = #comments == 0 and base_id or nil,
        -- Each file is one linear thread, so every later comment is a reply.
        parent_id = #comments > 0 and base_id or nil,
        scope = scope,
        file = frontmatter.file or "",
        line_start = has_lines and (tonumber(frontmatter.line_start) or 0) or nil,
        line_end = has_lines and (tonumber(frontmatter.line_end) or 0) or nil,
        author = author or vim.fn.expand("$USER"),
        timestamp = parse_time(time) or os.time(),
        context_lines = context_lines,
        anchor = anchor and vim.deepcopy(anchor) or nil,
        thread_id = frontmatter.thread_id,
        frontmatter = #comments == 0 and #extra > 0 and extra or nil,
      }
      expects_header = false
    elseif current then
      -- An older version moves the metadata into the text when it writes the file.
      local metadata = not current.metadata and vim.iter(text):all(function(other) return other == "" end)
        and line:match(metadata_pattern)
      local ok, decoded = pcall(vim.json.decode, metadata or "")
      if metadata and ok and type(decoded) == "table" then
        current.metadata = decoded
      else
        table.insert(text, line)
      end
      expects_header = line == "---" or (expects_header and line == "")
    end
  end
  finish()
  identify(comments, base_id)
  return utils.with_titles(comments)
end

--- Format a thread as Markdown.
---@param thread table[] Comments in order, starting with the root comment
---@return string
function M.format_thread_as_markdown(thread)
  if #thread == 0 then
    return ""
  end
  local root = thread[1]
  -- Not output.date_format: the times are read back from here.
  local date_format = "%Y-%m-%d %H:%M:%S"
  local lines = { "---" }
  local function add(line) table.insert(lines, line) end

  if root.scope == "file" or root.scope == "topic" then
    add("scope: " .. root.scope)
  end
  if root.scope ~= "topic" then
    add("file: " .. root.file)
  end
  if root.scope ~= "file" and root.scope ~= "topic" then
    add("line_start: " .. root.line_start)
    add("line_end: " .. root.line_end)
  end
  if root.anchor then
    add("anchor: " .. vim.json.encode(root.anchor))
  end
  add("time: " .. os.date(date_format, root.timestamp))
  if root.author then
    add("author: " .. root.author)
  end
  if root.thread_id then
    add("thread_id: " .. root.thread_id)
  end
  vim.list_extend(lines, root.frontmatter or {})
  add("---")
  add("")

  if root.context_lines and #root.context_lines > 0 then
    local fence = "```"
    for _, line in ipairs(root.context_lines) do
      local inner = line:match("^```+")
      if inner and #inner >= #fence then
        fence = inner .. "`"
      end
    end
    add("## Context")
    add("")
    add(fence .. vim.fn.fnamemodify(root.file, ":e"))
    vim.list_extend(lines, root.context_lines)
    add(fence)
    add("")
  end

  add("## Comments")
  add("")
  for index, comment in ipairs(thread) do
    if index > 1 then
      vim.list_extend(lines, { "", "---", "" })
    end
    add("### " .. (comment.author or vim.fn.expand("$USER")) .. " - " .. os.date(date_format, comment.timestamp))
    local metadata = vim.tbl_extend("force", comment.metadata or {}, { id = index > 1 and reply_key(comment.id or "") or nil })
    if next(metadata) then
      add("<!-- commentary: " .. vim.json.encode(metadata) .. " -->")
    end
    add("")
    vim.list_extend(lines, vim.tbl_map(escape, vim.split(comment.comment, "\n", { plain = true })))
  end
  return table.concat(lines, "\n")
end

--- Format one comment as a thread of its own.
---@param comment table
---@return string
function M.format_comment_as_markdown(comment)
  return M.format_thread_as_markdown({ comment })
end

--- The names of the review files in a directory, in order.
local function review_files(dir)
  local names = {}
  for name, kind in vim.fs.dir(dir) do
    if kind ~= "directory" and name:match("^[^.].*%.md$") then
      table.insert(names, name)
    end
  end
  table.sort(names)
  return names
end

--- The storage in one directory. Repeated calls return the same storage.
---@param dir string
---@return table store
function M.open(dir)
  if stores[dir] then
    return stores[dir]
  end

  local store = { directory = dir }
  stores[dir] = store
  local comments_cache = nil
  local cache_timestamp = 0
  local versions = {} ---@type table<string, string> Root ID to what identifies the contents of its file

  --- Load all comments from storage directory
  ---@return table[]
  local function load_comments()
    -- Check if directory exists
    if vim.fn.isdirectory(dir) == 0 then
      return {}
    end

    -- Check cache validity
    local dir_mtime = vim.fn.getftime(dir)
    if comments_cache and dir_mtime <= cache_timestamp then
      return comments_cache
    end

    local comments = {}
    versions = {}
    for _, name in ipairs(review_files(dir)) do
      local path = dir .. "/" .. name
      local stat = vim.uv.fs_stat(path)
      -- A file may be deleted since it was listed, or be claimed but still empty.
      local thread = parse_comment_from_file(stat and atomic.read(path) or "", name)
      if thread[1] then
        versions[thread[1].id] = table.concat({ stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, "-")
        vim.list_extend(comments, thread)
      end
    end

    -- Update cache
    comments_cache = comments
    cache_timestamp = dir_mtime

    return comments
  end

  --- Invalidate cache
  local function invalidate_cache()
    comments_cache = nil
    cache_timestamp = 0
  end

  --- Whether nobody changed the directory since the comments were loaded.
  local function is_cached()
    return comments_cache ~= nil and vim.fn.getftime(dir) <= cache_timestamp
  end

  --- Put a thread that was just written into the loaded comments, instead of
  --- reading every file again.
  ---@param root_id string
  ---@param thread table[] Empty when it was deleted
  local function remember(root_id, thread)
    local comments, placed = {}, false
    local function place()
      placed = true
      vim.list_extend(comments, thread)
    end
    for _, comment in ipairs(comments_cache) do
      local id = comment.parent_id or comment.id
      if not placed and id .. ".md" >= root_id .. ".md" then place() end
      if id ~= root_id then table.insert(comments, comment) end
    end
    if not placed then place() end
    comments_cache = comments
    cache_timestamp = vim.fn.getftime(dir)
  end

  local function path_of(root_id)
    return dir .. "/" .. root_id .. ".md"
  end

  --- The root of the thread that holds a comment.
  local function root_of(id)
    if vim.uv.fs_stat(path_of(id)) then
      return id
    end
    return id:match("^(.+)_comment_[%w-]+$") or id
  end

  --- Read one thread as it is now.
  ---@param id string ID of any comment in it
  ---@return table[] thread Empty when it does not exist
  function store.thread(id)
    local root_id = root_of(id)
    return parse_comment_from_file(atomic.read(path_of(root_id)) or "", root_id .. ".md")
  end

  --- Change a thread without losing what others write to it meanwhile. The edit
  --- gets the thread as it is now, and may run again if that changes.
  ---@param id string ID of any comment in the thread
  ---@param edit CommentaryEdit
  ---@return table[]? thread The thread after the change
  ---@return string? reason As in commentary.storage.edits; or "locked", "failed"
  ---@return table? current
  function store.change(id, edit)
    local root_id = root_of(id)
    local filepath = path_of(root_id)
    local cached = is_cached()
    local acquired, thread, reason, current = lock.with(dir, function()
      for _ = 1, 5 do
        local content = atomic.read(filepath)
        local before = parse_comment_from_file(content or "", root_id .. ".md")
        if #before == 0 then
          return nil, "missing"
        end
        local after, why, comment = edit(before)
        if not after then
          return nil, why, comment
        end
        local written, conflict, new_content
        if #after == 0 then
          conflict = atomic.read(filepath) ~= content
          written = not conflict and vim.uv.fs_unlink(filepath)
        else
          new_content = M.format_thread_as_markdown(after)
          written, conflict = atomic.write(filepath, new_content, content)
        end
        if written then
          return new_content and parse_comment_from_file(new_content, root_id .. ".md") or {}
        elseif not conflict then
          return nil, "failed"
        end
      end
      return nil, "changed"
    end)
    if thread and cached then
      remember(root_id, thread)
    else
      invalidate_cache()
    end
    if not acquired then
      return nil, "locked"
    end
    return thread, reason, current
  end

  --- Ensure storage directory exists (lazy creation)
  local function ensure_storage_dir()
      if vim.fn.isdirectory(dir) == 0 then
      vim.fn.mkdir(dir, "p")
    end
  end

  --- Initialize storage
  function store.init()
    -- Only run migration if storage directory already exists
      if vim.fn.isdirectory(dir) == 0 then
      return
    end

    -- Migrate comments from comments/ subdirectory back to root
    local comments_dir = dir .. "/comments"
    if vim.fn.isdirectory(comments_dir) == 1 then
      local comment_files = vim.fn.glob(comments_dir .. "/*.md", false, true)
      for _, filepath in ipairs(comment_files) do
        local filename = vim.fn.fnamemodify(filepath, ":t")
        local new_filepath = dir .. "/" .. filename
        -- Move file to root directory
        if vim.fn.filereadable(new_filepath) == 0 then
          vim.fn.rename(filepath, new_filepath)
        end
      end
      -- Remove empty comments directory
      vim.fn.delete(comments_dir, "d")
    end
  end

  --- Check if storage is active
  ---@return boolean
  function store.is_active()
    return true -- File storage is always active once initialized
  end

  --- Add a comment
  ---@param comment_data table
  ---@return string? id
  ---@return string? reason Why a reply was not added
  function store.add(comment_data)
    -- Add metadata
    comment_data.timestamp = comment_data.timestamp or os.time()

    -- A reply goes into the file of its thread
    if comment_data.parent_id then
      comment_data.id = new_reply_id(root_of(comment_data.parent_id))
      local thread, reason = store.change(comment_data.parent_id, edits.append(comment_data))
      return thread and comment_data.id, reason
    end

    -- For new comments (not replies), create a new file
    ensure_storage_dir()
    local cached = is_cached()
    local claimed = not comment_data.id
    local filename = claimed and claim_new_filename(dir) or (comment_data.id .. ".md")
    comment_data.id = parse_id(filename)
    comment_data.thread_id = comment_data.id .. "_thread"

    local filepath = dir .. "/" .. filename

    -- Format the comment with full context
    local ok, formatted_text = pcall(M.format_comment_as_markdown, comment_data)

    if ok and atomic.write(filepath, formatted_text) then
      if cached then
        remember(comment_data.id, parse_comment_from_file(formatted_text, filename))
      else
        invalidate_cache()
      end
      return comment_data.id
    else
      -- Do not leave the empty file that held the name
      if claimed then vim.uv.fs_unlink(filepath) end
      error(ok and "Failed to save comment to file" or formatted_text, 0)
    end
  end

  --- Store a thread that comes from another storage, in one write.
  ---@param comments table[] The thread, starting with its root comment
  ---@return string id ID of the root comment, a new one if its ID was taken here
  function store.adopt(comments)
    ensure_storage_dir()
    local filename = comments[1].id .. ".md"
    if not atomic.claim(dir .. "/" .. filename) then
      filename = claim_new_filename(dir)
    end
    local id = parse_id(filename)
    local thread = vim.deepcopy(comments)
    thread[1].id = id
    for _, comment in ipairs(thread) do
      comment.thread_id = id .. "_thread"
    end
    if not atomic.write(dir .. "/" .. filename, M.format_thread_as_markdown(thread)) then
      -- Do not leave the empty file that held the name
      vim.uv.fs_unlink(dir .. "/" .. filename)
      error("Failed to save thread to file")
    end
    invalidate_cache()
    return id
  end

  --- Get all comments
  ---@return table[]
  function store.get_all()
    return load_comments()
  end

  --- The versions of the files at the last complete read. A thread is unchanged
  --- as long as its version is.
  ---@return table<string, string> versions By ID of the root comment
  function store.versions()
    load_comments()
    return versions
  end

  --- Get a specific comment by ID
  ---@param id string
  ---@return table|nil
  function store.get(id)
    local comments = load_comments()
    for _, comment in ipairs(comments) do
      if comment.id == id then
        return vim.deepcopy(comment)
      end
    end
    return nil
  end

  --- Update a comment while preserving the rest of its thread
  ---@param id string Comment ID
  ---@param updates table Fields to update
  ---@param seen table? The comment that the user edited, to detect other changes
  ---@return boolean success
  ---@return string? reason
  ---@return table? current The comment as it is now, if it changed
  function store.update(id, updates, seen)
    local thread, reason, current = store.change(id, edits.update(id, updates, seen))
    return thread ~= nil, reason, current
  end

  --- Delete a comment and the replies after it
  ---@param id string
  ---@param seen table[]? Comments that the user agreed to delete
  ---@return boolean success
  ---@return string? reason
  function store.delete(id, seen)
    local thread, reason = store.change(id, edits.delete(id, seen))
    return thread ~= nil, reason
  end

  --- Clear all comments
  function store.clear()
    if vim.fn.isdirectory(dir) == 1 then
      local acquired = lock.with(dir, function()
        for _, name in ipairs(review_files(dir)) do
          vim.uv.fs_unlink(dir .. "/" .. name)
        end
      end)
      if not acquired then
        error("Another program is using the review files in " .. dir, 0)
      end
    end
    invalidate_cache()
  end

  --- Get comments for a specific file and line range
  ---@param file string
  ---@param line number
  ---@return table[]
  function store.get_at_location(file, line)
    local results = {}
    local comments = load_comments()

    for _, comment in ipairs(comments) do
      if comment.file == file and comment.line_start and line >= comment.line_start and line <= comment.line_end then
        table.insert(results, vim.deepcopy(comment))
      end
    end

    return results
  end

  --- Reload comments from storage (invalidate cache)
  function store.reload()
    invalidate_cache()
  end

  --- Adopt a complete background read without touching the filesystem.
  function store.accept_snapshot(comments)
    comments_cache = comments
    cache_timestamp = vim.fn.getftime(dir)
  end

  return store
end

-- The functions of a storage, called on this module, act on the storage of the
-- project in the current directory.
setmetatable(M, {
  __index = function(_, name)
    return M.open(utils.get_storage_dir(require("commentary.config").get("comment.storage.file.dir")))[name]
  end,
})

M._parse_comment_from_file = parse_comment_from_file

return M
