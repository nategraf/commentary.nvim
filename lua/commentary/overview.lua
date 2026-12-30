--- The Overview: the conversations of a project in two lines each, with those that wait
--- for the user first. Reading one is up to commentary.topic, or happens at the code.
local M = {}

local page = require("commentary.page")
local state = require("commentary.state")
local utils = require("commentary.utils")

local ON_CODE = 5 -- Threads on the code to show; the list is for finding others

local function plural(count, word)
  return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

--- The comments of a thread, with who wrote last and whether that waits for the user.
---@param data table As from commentary.thread
local function describe(data)
  local comments = vim.list_extend({ data.root_comment }, data.replies)
  local thread = { data = data, root = data.root_comment, count = #comments, last = comments[#comments] }
  -- One on the forge is the user's when they took part. Reports of bots ask for nothing.
  local own, last_person = not thread.root.source, nil
  for _, comment in ipairs(comments) do
    own = own or not comment.source or utils.is_mine(comment)
    if not comment.bot then last_person = comment end
  end
  thread.waits = own and last_person ~= nil and not utils.is_mine(last_person) and not thread.root.settled
  return thread
end

local function by_importance(a, b)
  if a.waits ~= b.waits then return a.waits end
  local first, second = a.last.timestamp or 0, b.last.timestamp or 0
  if first ~= second then return first > second end
  return tostring(a.root.id) < tostring(b.root.id)
end

--- Who approved and who wants changes: the last verdict of each reviewer.
local function verdicts(comments)
  local last, order = {}, {}
  for _, comment in ipairs(comments) do
    if comment.verdict then
      if not last[comment.author] then table.insert(order, comment.author) end
      last[comment.author] = comment.verdict
    end
  end
  local function by(verdict)
    return table.concat(vim.tbl_filter(function(author) return last[author] == verdict end, order), ", ")
  end
  local approved, refused = by("APPROVED"), by("CHANGES_REQUESTED")
  local parts = {}
  if approved ~= "" then table.insert(parts, "Approved by " .. approved) end
  if refused ~= "" then table.insert(parts, "Changes requested by " .. refused) end
  return #parts > 0 and table.concat(parts, " · ") or nil
end

---@param self CommentaryPage
---@param comments table[]
---@return CommentaryPageContent
local function render(self, comments)
  local lines, items, highlights = {}, {}, {}
  local function append(text, group, first)
    table.insert(lines, text)
    if group and #text > 0 then
      table.insert(highlights, { line = #lines, first = first or 0, last = #text, group = group })
    end
  end

  -- What this is, and where it stands
  local pull = state.get_pull(self.root)
  if pull then
    append(string.format("#%d %s", pull.number, (pull.title:gsub("\n", " "))), "CommentaryPageHeading")
    append(table.concat({
      (pull.state or "open"):gsub("^%l", string.upper),
      (pull.author or "") .. (pull.base_name and " into " .. pull.base_name or ""),
      pull.forge .. " as of " .. page.when(pull.fetched_at),
    }, " · "), "CommentaryPageDetail")
    local verdict = verdicts(comments)
    if verdict then append(verdict) end
  else
    append(vim.fs.basename(self.root), "CommentaryPageHeading")
    local key = page.key_of("fetch")
    append("No pull request is shown" .. (key and " · " .. key .. " looks for one" or ""), "CommentaryPageDetail")
  end
  local staged = #vim.tbl_filter(utils.is_staged, comments)
  if staged > 0 then
    local key = page.key_of("finish_review")
    append(plural(staged, "staged comment") .. (key and " · " .. key .. " finishes the review" or ""))
  end

  local topics, code, resolved = {}, {}, 0
  for _, data in pairs(require("commentary.thread").build_thread_tree(comments)) do
    local thread = describe(data)
    if utils.is_topic(thread.root) then
      table.insert(topics, thread)
    elseif thread.root.settled then
      resolved = resolved + 1
    else
      table.insert(code, thread)
    end
  end

  local function section(name, threads, limit)
    table.sort(threads, by_importance)
    local waiting = #vim.tbl_filter(function(thread) return thread.waits end, threads)
    append("")
    append(name .. (waiting > 0 and string.format(" · %d wait%s for you", waiting, waiting == 1 and "s" or "") or ""),
      "CommentaryPageHeading")
    for index = 1, math.min(#threads, limit or #threads) do
      local thread = threads[index]
      local root, last = thread.root, thread.last
      local first = #lines + 1
      local title = utils.is_topic(root) and (root.title or utils.topic_title(root.comment)) or utils.location(root)
      local label = vim.trim(require("commentary.list").label(root))
      append((thread.waits and "● " or "  ") .. title .. (label ~= "" and " " .. label or ""))
      if thread.waits then
        table.insert(highlights, { line = first, first = 0, last = #"●", group = "CommentaryPageWaiting" })
      end
      local text = last.comment
      if utils.is_topic(root) and thread.count == 1 and not root.source then
        text = select(2, utils.topic_title(text)) -- The title is above already.
      end
      append("    " .. table.concat(vim.tbl_filter(function(part) return part ~= "" end, {
        (utils.is_mine(last) and "you" or last.author .. (last.bot and " (bot)" or "")) .. ", " .. page.when(last.timestamp),
        thread.count > 1 and plural(thread.count, "comment") or "",
        utils.shorten(utils.gist(text), 160),
      }), " · "), "CommentaryPageDetail")
      table.insert(items, { id = require("commentary.thread").key(root), first = first, last = #lines, comment = root,
        thread = thread.data })
    end
  end

  section("Topics", topics)
  if #topics == 0 then
    local key = page.key_of("new_topic")
    append("  None yet. " .. (key or ":CommentaryTopic") .. " starts one: a question to an agent, a decision, a plan.",
      "CommentaryPageDetail")
  end
  section("On the code", code, ON_CODE)
  local rest = {}
  if #code > ON_CODE then table.insert(rest, #code - ON_CODE .. " more") end
  if resolved > 0 then table.insert(rest, resolved .. " resolved") end
  if #rest > 0 then
    local key = page.key_of("list_comments")
    append("  " .. table.concat(rest, ", ") .. (key and " · " .. key .. " lists them" or ""), "CommentaryPageDetail")
  elseif #code == 0 then
    append("  No open threads.", "CommentaryPageDetail")
  end
  return { lines = lines, items = items, highlights = highlights }
end

--- Open the conversation at the cursor.
---@param split "left"|"below"|"above"|"right"|nil
local function open_current(split)
  local item = page.current(vim.api.nvim_get_current_buf())
  if not item then
    vim.notify("No topic or thread at the cursor")
  elseif utils.is_topic(item.comment) then
    require("commentary.topic").open(item.comment.root, item.comment.thread_id, { split = split })
  elseif split then
    require("commentary.ui").show_comment_list(vim.list_extend({ item.thread.root_comment }, item.thread.replies),
      { split = split, win = vim.api.nvim_get_current_win() })
  else
    require("commentary.list").open_thread(item.thread)
  end
end

--- Put the cursor on the thread of a comment.
---@param buf integer
---@param id string
function M.go_to(buf, id)
  local self = page.get(buf)
  local comment = self and state.get_comment(id, self.root)
  if comment then page.go_to(buf, require("commentary.thread").key(comment)) end
end

--- The keys that open a thread, as configured for the code.
---@param open fun(split: string?)
---@return table[]
function M.opening_keys(open)
  local key_of, keys = require("commentary.ui").configured_key, {}
  local function add(key, split, desc)
    if key then table.insert(keys, { key, function() open(split) end, desc }) end
  end
  add(key_of("show_comment"), nil, "Open the thread")
  for _, side in ipairs({ "left", "below", "above", "right" }) do
    add(key_of("show_comment_" .. side), side, "Open the thread in a split")
  end
  return keys
end

--- Show the Overview of a project in the current window.
---@param root string
function M.open(root)
  local keys = M.opening_keys(open_current)
  table.insert(keys, { "<CR>", function() open_current() end, "Open the thread" })
  local new = vim.api.nvim_get_current_buf()
  local buf = page.show({
    kind = "overview", root = root, render = render, filetype = "commentary-overview", keys = keys,
    hints = { { "<CR>", "open" }, { "new_topic", "new topic" }, { "reply_comment", "answer" }, { "delete_comment", "delete" } },
  })
  -- The first time, start at what matters most.
  local self = buf and page.get(buf)
  if self and not self.visited and new ~= buf and self.items[1] then
    self.visited = true
    page.go_to(buf, self.items[1].id)
  end
end

return M
