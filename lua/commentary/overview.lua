--- The Overview: a page about the work as a whole, rather than about lines of code.
--- It shows the pull request and what is said about it in general.
---
--- Long comments by bots take one line until they are opened. They are not left out,
--- as they can be anything: a table of test coverage, but also the review of an agent.
local M = {}

local state = require("commentary.state")
local utils = require("commentary.utils")

local PREFIX = "commentary://overview/"
local SHORT = 3 -- Lines of a comment by a bot that are not worth folding

---@class CommentaryPage
---@field root string
---@field open table<string, boolean> Comments by bots that are shown in full, by ID
---@field lines string[]?
---@field owners table<integer, table> The comment that a line belongs to
---@field starts integer[] Lines where comments start

local pages = {} ---@type table<integer, CommentaryPage> by buffer

local function plural(count, word)
  return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

local function date(timestamp)
  return os.date(require("commentary.config").get("output.date_format"), timestamp)
end

--- The text to show, without what the forge hides at its start, such as the marks that
--- bots find their comments by.
local function visible_text(comment)
  local text = vim.trim(comment.comment)
  while text:find("^<!%-%-.-%-%->") do
    text = vim.trim((text:gsub("^<!%-%-.-%-%->", "", 1)))
  end
  return text
end

local function is_foldable(comment)
  return comment.bot and select(2, visible_text(comment):gsub("\n", "")) >= SHORT
end

--- The threads on the code, in numbers.
local function code_summary(comments)
  local open, own, resolved, staged = 0, 0, 0, 0
  for _, comment in ipairs(comments) do
    if utils.is_staged(comment) then staged = staged + 1 end
    if not comment.parent_id and not utils.is_topic(comment) then
      if comment.settled then
        resolved = resolved + 1
      else
        open = open + 1
        own = own + (comment.source and 0 or 1)
      end
    end
  end
  local parts = { plural(open, "open thread") .. (own > 0 and own < open and " (" .. own .. " only here)" or "") }
  if resolved > 0 then table.insert(parts, resolved .. " resolved") end
  if staged > 0 then table.insert(parts, plural(staged, "staged comment")) end
  local key = require("commentary.ui").configured_key("list_comments")
  return "On the code: " .. table.concat(parts, ", ") .. (key and #comments > 0 and ". `" .. key .. "` lists them." or ".")
end

---@param page CommentaryPage
---@param comments table[] Those of its project
---@return string[] lines
---@return table<integer, table> owners
---@return integer[] starts
local function render(page, comments)
  local lines, owners, starts = {}, {}, {}
  local function append(text, comment)
    for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
      table.insert(lines, line)
      owners[#lines] = comment
    end
  end

  local pull = state.get_pull(page.root)
  if pull then
    append(string.format("# %s (#%d)", pull.title:gsub("\n", " "), pull.number))
    append("")
    append((pull.state and pull.state:gsub("^%l", string.upper) or "Pull request")
      .. (pull.author and " by " .. pull.author or "")
      .. (pull.base_name and ", into `" .. pull.base_name .. "`" or "")
      .. ", fetched " .. date(pull.fetched_at))
    append("")
    append("<" .. pull.url .. ">")
  else
    append("# " .. vim.fs.basename(page.root))
    append("")
    append("No pull request is shown. `:CommentaryFetch` looks for the one of the checked out commit.")
  end
  append("")
  append(code_summary(comments))
  if not pull then return lines, owners, starts end

  -- They are in the order of the discussion already.
  local discussion = vim.tbl_filter(utils.is_topic, comments)
  append("")
  append(string.format("## Discussion on %s%s", pull.forge, #discussion > 0 and " (" .. #discussion .. ")" or ""))
  if #discussion == 0 then
    append("")
    append("Nothing yet, as of the last fetch.")
  end
  local after_folded = false
  for index, comment in ipairs(discussion) do
    local foldable = is_foldable(comment)
    local folded = foldable and not page.open[comment.id]
    append("", discussion[index - 1])
    if index > 1 and not (folded and after_folded) then
      append("---", comment)
      append("", comment)
    end
    after_folded = folded
    table.insert(starts, #lines + 1)
    local name = comment.author .. (comment.bot and " (bot)" or "")
    if folded then
      local gist = utils.gist(comment.comment)
      if vim.fn.strchars(gist) > 80 then gist = vim.fn.strcharpart(gist, 0, 79) .. "…" end
      append(string.format("▸ **%s** - %s: %s", name, date(comment.timestamp), gist), comment)
    else
      append(string.format("### %s%s - %s", foldable and "▾ " or "", name, date(comment.timestamp)), comment)
      append("", comment)
      append(visible_text(comment), comment)
    end
  end
  return lines, owners, starts
end

--- Where a cursor is, in terms that hold after the page changed.
local function place_of(page, line)
  local comment, first = page.owners[line], line
  while comment and page.owners[first - 1] == comment do first = first - 1 end
  return { id = comment and comment.id, offset = line - first, line = line }
end

local function line_of(page, place)
  for line = 1, place.id and #page.lines or 0 do
    local comment = page.owners[line]
    if comment and comment.id == place.id then
      local last = line
      while last - line < place.offset and page.owners[last + 1] == comment do last = last + 1 end
      return last
    end
  end
  return math.min(place.line, #page.lines)
end

---@param buf integer
---@param comments table[]? All comments; read if absent
local function draw(buf, comments)
  local page = pages[buf]
  comments = comments and vim.tbl_filter(function(comment) return comment.root == page.root end, comments)
    or state.get_comments(page.root)
  local lines, owners, starts = render(page, comments)
  local places = {}
  for _, win in ipairs(page.lines and vim.fn.win_findbuf(buf) or {}) do
    places[win] = place_of(page, vim.api.nvim_win_get_cursor(win)[1])
  end
  if vim.deep_equal(page.lines, lines) then return end
  page.lines, page.owners, page.starts = lines, owners, starts
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  for win, place in pairs(places) do
    vim.api.nvim_win_set_cursor(win, { line_of(page, place), 0 })
  end
  require("commentary.ui").setup_comment_actions(buf, owners, M.refresh, true)
end

--- Put the cursor at the start of a comment.
local function go_to(buf, id)
  local page = pages[buf]
  for _, line in ipairs(page.starts) do
    if page.owners[line].id == id then
      vim.api.nvim_win_set_cursor(0, { line, 0 })
    end
  end
end

--- Open or fold the comment at the cursor.
local function toggle(buf)
  local page = pages[buf]
  local comment = page.owners[vim.api.nvim_win_get_cursor(0)[1]]
  if not comment or not is_foldable(comment) then
    vim.notify("Only long comments by bots can be folded")
    return
  end
  page.open[comment.id] = not page.open[comment.id] or nil
  draw(buf)
  go_to(buf, comment.id)
end

--- Go to another comment on the page.
---@param buf integer
---@param direction 1|-1
local function jump(buf, direction)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.tbl_filter(function(line) return (line - row) * direction > 0 end, pages[buf].starts)
  local index = direction > 0 and math.min(vim.v.count1, #lines) or math.max(#lines + 1 - vim.v.count1, 1)
  if lines[index] then
    vim.api.nvim_win_set_cursor(0, { lines[index], 0 })
  end
end

---@param root string
---@return integer buf
local function create(root)
  local buf = vim.api.nvim_create_buf(false, true)
  pages[buf] = { root = root, open = {}, owners = {}, starts = {} }
  vim.b[buf].commentary_root = root
  vim.api.nvim_buf_set_name(buf, PREFIX .. root)
  draw(buf)
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_create_autocmd("BufWipeout", { buffer = buf, callback = function() pages[buf] = nil end })
  vim.api.nvim_create_autocmd("BufWinEnter", { buffer = buf, callback = function() state.request_sync() end })

  local key_of = require("commentary.ui").configured_key
  local function map(key, action, desc)
    if key then vim.keymap.set("n", key, action, { buffer = buf, silent = true, desc = desc }) end
  end
  map("<Tab>", function() toggle(buf) end, "Open or fold the comment")
  map("za", function() toggle(buf) end, "Open or fold the comment")
  map(key_of("next_comment"), function() jump(buf, 1) end, "Next comment")
  map(key_of("previous_comment"), function() jump(buf, -1) end, "Previous comment")
  map("q", function()
    if not pcall(vim.cmd, "buffer #") then vim.cmd("enew") end
  end, "Leave the Overview page")
  return buf
end

--- Show the page of a project in the current window.
---@param root string
---@param comment table? Go to this one, and show it in full
function M.open(root, comment)
  require("commentary.ui").leave_own_window()
  local buf
  for existing, page in pairs(pages) do
    if page.root == root and vim.api.nvim_buf_is_valid(existing) then buf = existing end
  end
  buf = buf or create(root)
  if comment then pages[buf].open[comment.id] = true end
  draw(buf)
  vim.api.nvim_win_set_buf(0, buf)
  vim.wo[0][0].wrap = true
  vim.wo[0][0].linebreak = true
  if comment then go_to(buf, comment.id) end
end

--- Bring the pages that are visible up to date.
---@param comments table[]? All comments, if the caller has them
function M.refresh(comments)
  for buf in pairs(pages) do
    if vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) > 0 then draw(buf, comments) end
  end
end

return M
