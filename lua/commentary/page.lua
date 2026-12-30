--- Pages: buffers with comments that take a whole window, and follow the comments while
--- these change. What is on them is up to commentary.overview and commentary.topic.
---
--- A page consists of items, such as a comment. When it changes, the cursor stays on its
--- item, on the same row of the window.
local M = {}

local state = require("commentary.state")
local ui = require("commentary.ui")

---@class CommentaryPageItem
---@field id string
---@field first integer
---@field last integer
---@field comment table What the keys for comments act on
---@field thread table? As from commentary.thread

---@class CommentaryPageContent
---@field lines string[]
---@field items CommentaryPageItem[]
---@field highlights { line: integer, first: integer, last: integer, group: string }[]?

---@class CommentaryPage
---@field kind "overview"|"topic"
---@field root string
---@field id string? What it shows, if there can be several of the kind
---@field render fun(page: CommentaryPage, comments: table[]): CommentaryPageContent? Nothing if that does not exist
---@field filetype string
---@field keys { [1]: string, [2]: fun(), [3]: string }[] Keys, what they do, and a description
---@field hints { [1]: string, [2]: string }[] Keys to show, and what they do in a word
---@field follow boolean? Show a new last item, if the end of the page is in view
---@field wrap boolean?
---@field open table<string, boolean> Items that the user unfolded
---@field lines string[]?
---@field items CommentaryPageItem[]

local pages = {} ---@type table<integer, CommentaryPage> by buffer
local latest = {} ---@type table<integer, { top: integer, line: integer }> Windows that were put at their last item
local ns = vim.api.nvim_create_namespace("CommentaryPage")

--- How the user would write a key, with the leader that is set.
---@param key string
---@return string
function M.show_key(key)
  local leader = vim.g.mapleader or "\\"
  leader = leader == " " and "<Space>" or leader
  key = key:gsub("<[lL]eader>", function() return leader end)
  return key == "<CR>" and "Enter" or key
end

--- The configured key of an action, as the user would write it.
---@param action string
---@return string?
function M.key_of(action)
  local key = ui.configured_key(action)
  return key and M.show_key(key)
end

--- A time of day for today, and else a date. Unlike "5 minutes ago" it stays true.
---@param timestamp integer
---@return string
function M.when(timestamp)
  local day, now = os.date("%Y-%m-%d", timestamp), os.time()
  if day == os.date("%Y-%m-%d", now) then
    return os.date("%H:%M", timestamp) --[[@as string]]
  elseif day == os.date("%Y-%m-%d", now - 86400) then
    return "yesterday " .. os.date("%H:%M", timestamp)
  elseif day:sub(1, 4) == os.date("%Y", now) then
    return (os.date("%d %b", timestamp):gsub("^0", ""))
  end
  return day --[[@as string]]
end

---@param buf integer
---@return CommentaryPage?
function M.get(buf)
  return pages[buf]
end

---@param page CommentaryPage
---@param line integer
---@return CommentaryPageItem?
local function item_at(page, line)
  for _, item in ipairs(page.items) do
    if line >= item.first and line <= item.last then return item end
  end
end

--- The item at the cursor.
---@param buf integer
---@return CommentaryPageItem?
function M.current(buf)
  return item_at(pages[buf], vim.api.nvim_win_get_cursor(0)[1])
end

--- Put the last item at the bottom of a window, or its start at the top if it is long.
local function show_last(win, page)
  local item = page.items[#page.items]
  if not item then return end
  vim.api.nvim_win_call(win, function()
    local top = require("commentary.list-preview").top_line(win, item.first)
    vim.fn.winrestview({ lnum = item.first, col = 0, topline = top, skipcol = 0 })
    latest[win] = { top = vim.fn.line("w0"), line = item.first }
  end)
end

--- Leave the page in a window: for what was there before, or by closing a split that was
--- opened for it.
---@param win integer
local function leave(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local back = vim.w[win].commentary_back or {}
  local target
  while #back > 0 and not target do
    local candidate = table.remove(back)
    target = candidate ~= buf and vim.api.nvim_buf_is_valid(candidate) and candidate or nil
  end
  vim.w[win].commentary_back = back
  if target then
    vim.api.nvim_win_set_buf(win, target)
  elseif not (vim.w[win].commentary_split and pcall(vim.api.nvim_win_close, win, false)) then
    vim.api.nvim_win_call(win, function() vim.cmd("enew") end)
  end
end

---@param buf integer
---@param comments table[]? All comments; read if absent
local function draw(buf, comments)
  local page = pages[buf]
  local loaded = state.is_loaded(page.root)
  comments = comments and vim.tbl_filter(function(comment) return comment.root == page.root end, comments)
    or state.get_comments(page.root)
  local content = loaded and page.render(page, comments)
    or not loaded and { lines = page.lines or { "Reading the comments…" }, items = page.items } or nil
  if not content then
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do leave(win) end
    vim.schedule(function()
      if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
    end)
    return
  end

  local views, last_item = {}, page.items[#page.items]
  for _, win in ipairs(page.lines and vim.fn.win_findbuf(buf) or {}) do
    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local item = item_at(page, view.lnum)
    local at_end = vim.api.nvim_win_call(win, function() return vim.fn.line("w$") end) == #page.lines
    views[win] = { view = view, item = item, at_end = at_end and item == last_item }
  end
  local changed = not vim.deep_equal(page.lines, content.lines)
  page.items = content.items
  if changed then
    page.lines = content.lines
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, content.lines)
    vim.bo[buf].modifiable = false
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, highlight in ipairs(content.highlights or {}) do
    vim.api.nvim_buf_set_extmark(buf, ns, highlight.line - 1, highlight.first, {
      end_col = highlight.last, hl_group = highlight.group,
    })
  end
  local by_line = {}
  for _, item in ipairs(page.items) do
    for line = item.first, item.last do by_line[line] = item.comment end
  end
  ui.setup_comment_actions(buf, by_line, function() M.refresh() end, true)

  local new_last = page.items[#page.items]
  for win, old in pairs(changed and views or {}) do
    if page.follow and old.at_end and last_item and new_last and new_last.id ~= last_item.id then
      show_last(win, page)
    else
      local view, line = old.view, old.view.lnum
      for _, item in ipairs(old.item and page.items or {}) do
        if item.id == old.item.id then
          line = math.min(item.first + view.lnum - old.item.first, item.last)
        end
      end
      line = math.min(line, #page.lines)
      view.topline = math.max(1, view.topline + line - view.lnum)
      view.lnum = line
      vim.api.nvim_win_call(win, function() vim.fn.winrestview(view) end)
    end
  end
end

--- Put the cursor on an item.
---@param buf integer
---@param id string
function M.go_to(buf, id)
  for _, item in ipairs(pages[buf].items) do
    if item.id == id then
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        vim.api.nvim_win_set_cursor(win, { item.first, 0 })
      end
    end
  end
end

--- Unfold the item at the cursor, or fold it again.
---@param buf integer
---@param id string
function M.toggle(buf, id)
  local page = pages[buf]
  page.open[id] = not page.open[id] or nil
  draw(buf)
  M.go_to(buf, id)
end

--- Go to another item.
local function jump(buf, direction)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local starts = {}
  for _, item in ipairs(pages[buf].items) do
    if (item.first - row) * direction > 0 then table.insert(starts, item.first) end
  end
  local index = direction > 0 and math.min(vim.v.count1, #starts) or math.max(#starts + 1 - vim.v.count1, 1)
  if starts[index] then vim.api.nvim_win_set_cursor(0, { starts[index], 0 }) end
end

---@param page CommentaryPage
---@return integer buf
local function create(page)
  local buf = vim.api.nvim_create_buf(false, true)
  page.open, page.items = {}, {}
  pages[buf] = page
  vim.b[buf].commentary_root, vim.b[buf].commentary_page = page.root, page.kind
  vim.api.nvim_buf_set_name(buf, table.concat({ "commentary:/", page.kind, page.root }, "/")
    .. (page.id and "//" .. page.id or ""))
  vim.bo[buf].modifiable = false
  draw(buf)
  if not pages[buf] then return buf end
  vim.bo[buf].filetype = page.filetype

  local group = vim.api.nvim_create_augroup("CommentaryPage" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, callback = function()
    pages[buf] = nil
    vim.schedule(function() pcall(vim.api.nvim_del_augroup_by_id, group) end)
  end })
  -- A page that is not visible does not follow the comments.
  vim.api.nvim_create_autocmd("BufWinEnter", { group = group, buffer = buf, callback = function()
    vim.schedule(function()
      if pages[buf] then M.refresh() end
    end)
    state.request_sync()
  end })

  local function map(key, action, desc)
    if key then vim.keymap.set("n", key, action, { buffer = buf, silent = true, nowait = #key == 1, desc = desc }) end
  end
  ui.setup_file_navigation(buf)
  map(ui.configured_key("next_comment"), function() jump(buf, 1) end, "Next item")
  map(ui.configured_key("previous_comment"), function() jump(buf, -1) end, "Previous item")
  map("q", function() leave(vim.api.nvim_get_current_win()) end, "Go back")
  map("g?", "<cmd>help commentary-overview<CR>", "Help for this page")
  for _, key in ipairs(page.keys) do map(key[1], key[2], key[3]) end
  return buf
end

--- The keys, for the top of the window.
local function winbar(page)
  local parts = {}
  for _, hint in ipairs(vim.list_extend(vim.list_extend({}, page.hints), { { "q", "back" }, { "g?", "help" } })) do
    local key = hint[1]:match("^[a-z_]+$") and #hint[1] > 1 and M.key_of(hint[1])
      or not hint[1]:match("^[a-z_][a-z_]+$") and M.show_key(hint[1])
    if key then table.insert(parts, key .. " " .. hint[2]) end
  end
  return "%#CommentaryPageDetail# " .. table.concat(parts, "  "):gsub("%%", "%%%%") .. "%<"
end

--- Show a page, in the current window or in a split.
---@param page CommentaryPage Used if there is none yet for the same
---@param split "left"|"below"|"above"|"right"|nil
---@return integer? buf Nothing if what it would show does not exist
function M.show(page, split)
  local buf
  for existing, other in pairs(pages) do
    if other.kind == page.kind and other.root == page.root and other.id == page.id then buf = existing end
  end
  if buf then draw(buf) else buf = create(page) end
  page = pages[buf]
  if not page or not page.lines then return nil end

  local before = vim.api.nvim_get_current_buf()
  if split then
    local win = vim.api.nvim_open_win(buf, true, { split = split, win = 0 })
    vim.w[win].commentary_split, vim.w[win].commentary_back = true, {}
  elseif before ~= buf then
    ui.leave_own_window()
    before = vim.api.nvim_get_current_buf()
    -- From another buffer than a page, start over.
    local back = pages[before] and vim.w.commentary_back or {}
    vim.w.commentary_back = vim.list_extend(back, { before })
    vim.api.nvim_win_set_buf(0, buf)
  end
  local options = vim.wo[0][0]
  options.wrap, options.linebreak = page.wrap == true, true
  options.number, options.relativenumber, options.list = false, false, false
  options.winbar = winbar(page)
  return buf
end

--- Show the last item of a page in the current window.
---@param buf integer
function M.show_last(buf)
  show_last(vim.api.nvim_get_current_win(), pages[buf])
end

--- Whether a page is on the screen.
---@param kind string
---@param root string
---@param id string?
---@return boolean
function M.is_visible(kind, root, id)
  for buf, page in pairs(pages) do
    if page.kind == kind and page.root == root and page.id == id then
      return vim.iter(vim.fn.win_findbuf(buf)):any(function(win)
        return vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
      end)
    end
  end
  return false
end

--- Bring the pages that are on the screen up to date.
---@param comments table[]? All comments, if the caller has them
function M.refresh(comments)
  for _, buf in ipairs(vim.tbl_keys(pages)) do
    if vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) > 0 then draw(buf, comments) end
  end
end

-- md-mode.nvim changes how many rows the text takes, after it is shown.
vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("CommentaryPageLatest", { clear = true }),
  pattern = "MdModeDraw",
  callback = function(args)
    local page = pages[args.data and args.data.buf]
    for _, win in ipairs(page and vim.fn.win_findbuf(args.data.buf) or {}) do
      local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
      local put = latest[win]
      if put and view.topline == put.top and view.lnum == put.line then
        show_last(win, page)
      else
        latest[win] = nil
      end
    end
  end,
})

return M
