--- A topic: a thread about the work as a whole, on a page of its own. It can stay open
--- beside the code, and shows what others write there, like a chat.
---
--- The discussion of a pull request is one as well. Long comments by bots in it take one
--- line until they are opened. They are not left out, as they can be anything: a table of
--- test coverage, but also the review of an agent.
local M = {}

local page = require("commentary.page")
local state = require("commentary.state")
local utils = require("commentary.utils")

local TITLE = 100 -- Characters of a first line that is still a title, and not a paragraph
local SHORT = 3 -- Lines of a comment by a bot that are not worth folding

--- The text to show, without what a forge hides at its start, such as the marks that bots
--- find their comments by.
local function visible_text(comment)
  local text = vim.trim(comment.comment)
  while comment.source and text:find("^<!%-%-.-%-%->") do
    text = vim.trim((text:gsub("^<!%-%-.-%-%->", "", 1)))
  end
  return text
end

local function is_foldable(comment)
  return comment.bot and select(2, visible_text(comment):gsub("\n", "")) >= SHORT
end

--- Who wrote a comment. In a discussion elsewhere, tell what is not there.
local function author_of(comment, source)
  local notes = {}
  if comment.bot then table.insert(notes, "bot") end
  if source and not comment.source then table.insert(notes, "not on " .. source) end
  if utils.is_staged(comment) then table.insert(notes, "staged") end
  return (comment.author or vim.fn.expand("$USER")) .. (#notes > 0 and " (" .. table.concat(notes, ", ") .. ")" or "")
end

---@param self CommentaryPage
---@param comments table[]
---@return CommentaryPageContent?
local function render(self, comments)
  comments = vim.tbl_filter(function(comment)
    return comment.thread_id == self.id and utils.is_topic(comment)
  end, comments)
  if #comments == 0 then return nil end
  local data = select(2, next(require("commentary.thread").build_thread_tree(comments)))
  if not data then return nil end
  local root, lines, items = data.root_comment, {}, {}
  local function append(text)
    vim.list_extend(lines, vim.split(text, "\n", { plain = true }))
  end

  -- The first comment has the title.
  local title, text = utils.topic_title(root.comment)
  local pull = root.source and state.get_pull(self.root)
  if pull then
    title, text = string.format("%s (#%d)", pull.title:gsub("\n", " "), pull.number), visible_text(root)
  elseif vim.fn.strchars(title) > TITLE then
    title, text = utils.shorten(title, TITLE), root.comment
  end
  append("# " .. title)
  if pull then
    append("")
    append("<" .. pull.url .. ">")
  end
  append("")
  append(author_of(root, nil) .. ", " .. page.when(root.timestamp))
  if text ~= "" then
    append("")
    append(text)
  end
  table.insert(items, { id = root.id, first = 1, last = #lines, comment = root })

  local after_folded = false
  for _, comment in ipairs(data.replies) do
    local foldable = is_foldable(comment)
    local folded = foldable and not self.open[comment.id]
    append("")
    if not (folded and after_folded) then append("---\n") end
    after_folded = folded
    local first = #lines + 1
    local author, time = author_of(comment, root.source), page.when(comment.timestamp)
    if folded then
      append(string.format("▸ **%s** - %s: %s", author, time, utils.shorten(utils.gist(comment.comment), 80)))
    else
      append(string.format("### %s%s - %s", foldable and "▾ " or "", author, time))
      append("")
      append(visible_text(comment))
    end
    table.insert(items, { id = comment.id, first = first, last = #lines, comment = comment })
  end
  -- The space above a comment belongs to it, so that every line has one.
  for index, item in ipairs(items) do
    if index > 1 then items[index - 1].last = item.first - 1 end
  end
  return { lines = lines, items = items }
end

--- Unfold the comment at the cursor, or fold it again.
local function toggle()
  local buf = vim.api.nvim_get_current_buf()
  local item = page.current(buf)
  if item and is_foldable(item.comment) then
    page.toggle(buf, item.id)
  else
    vim.notify("Only long comments by bots can be folded")
  end
end

--- Show a topic, at its last comment.
---@param root string Project
---@param id string Its thread ID
---@param options { split: ("left"|"below"|"above"|"right")?, comment: string? }? Where, and a comment to go to instead
function M.open(root, id, options)
  options = options or {}
  local keys = require("commentary.overview").opening_keys(function(split)
    if split then M.open(root, id, { split = split }) end
  end)
  vim.list_extend(keys, {
    { "<Tab>", toggle, "Unfold or fold the comment" },
    { "za", toggle, "Unfold or fold the comment" },
  })
  local buf = page.show({
    kind = "topic", root = root, id = id, render = render, filetype = "markdown", keys = keys, wrap = true, follow = true,
    hints = { { "reply_comment", "answer" }, { "edit_comment", "edit" }, { "delete_comment", "delete" },
      { "new_topic", "new topic" } },
  }, options.split)
  if not buf then
    vim.notify("This topic does not exist any more", vim.log.levels.WARN)
  elseif options.comment then
    local self = page.get(buf)
    if self and not self.open[options.comment] then page.toggle(buf, options.comment) end
    page.go_to(buf, options.comment)
  else
    page.show_last(buf)
  end
end

return M
