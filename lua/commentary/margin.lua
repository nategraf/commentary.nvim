--- Comments shown beside the text, level with the lines they are about.
---
--- The margin is a narrow window to the right of the source window. When the
--- source window is too narrow to give up that space, comments fall back to
--- `ui.margin.narrow`: "eol", "below", or "cursor".
local M = {}

local ns_margin = vim.api.nvim_create_namespace("CommentaryMargin")
local ns_below = vim.api.nvim_create_namespace("CommentaryMarginBelow")

---@class CommentaryMarginHost
---@field window fun(threads: integer, width: integer): integer? Margin window, or nil when there is no room.
--- The host clears a window it takes back.
---@field below (fun(line: integer): integer, string?)? Line to put a "below" comment under, and a label for it
---@field indent (fun(): integer, integer)? Text indent and text width for "below" comments

local hosts = {} ---@type table<integer, CommentaryMarginHost>
local owned = {} ---@type table<integer, integer> source window -> margin window
local widths = {} ---@type table<integer, integer> source window -> width given to its margin
local snapshot = {} ---@type table<integer, table[]> buffer -> comments
local float, pending

local function options()
  return require("commentary.config").get("ui.margin") or {}
end

function M.enabled()
  return options().enabled == true
end

--- The bar and the blank columns beside the text of a comment.
local frame = 4

--- The most columns the text of a comment may take.
local function widest()
  return math.max(options().width, options().max_width or 0)
end

--- Columns for a margin window, when `available` is shared with the text and the
--- separator. What is left after `text_width` columns for the text is halved.
---@param available integer
---@return integer? width Nil when it does not fit
local function width_for(available)
  local config = options()
  local text = available - 1 - config.width - frame
  if text < config.min_text_width then
    return nil
  end
  local spare = math.max(0, text - math.max(config.min_text_width, config.text_width))
  return math.min(config.width + math.floor(spare / 2), widest()) + frame
end

--- Let a layout plugin provide the margin window for a source window.
---@param win integer
---@param host CommentaryMarginHost
function M.set_host(win, host)
  hosts[win] = host
end

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

local function wrap(text, width)
  local lines = {}
  for _, paragraph in ipairs(vim.split(text, "\n")) do
    local line = ""
    for word in paragraph:gmatch("%S+") do
      while vim.fn.strdisplaywidth(word) > width do
        if line ~= "" then
          table.insert(lines, line)
          line = ""
        end
        table.insert(lines, vim.fn.strcharpart(word, 0, width))
        word = vim.fn.strcharpart(word, width)
      end
      local joined = line == "" and word or line .. " " .. word
      if vim.fn.strdisplaywidth(joined) > width then
        table.insert(lines, line)
        line = word
      else
        line = joined
      end
    end
    table.insert(lines, line)
  end
  return lines
end

--- Group a buffer's comments into threads, in the order of their lines.
local function threads_of(comments)
  local by_id, threads = {}, {}
  for _, comment in ipairs(comments or {}) do
    local id = require("commentary.thread").key(comment)
    if not by_id[id] then
      by_id[id] = { comments = {} }
      table.insert(threads, by_id[id])
    end
    table.insert(by_id[id].comments, comment)
  end
  for _, thread in ipairs(threads) do
    table.sort(thread.comments, function(a, b)
      if (a.parent_id == nil) ~= (b.parent_id == nil) then
        return a.parent_id == nil
      end
      return (a.timestamp or 0) < (b.timestamp or 0)
    end)
    -- Threads on the whole file are at its top.
    thread.on_file = require("commentary.utils").is_file_comment(thread.comments[1])
    thread.first, thread.last = thread.comments[1].line_start or 1, thread.comments[1].line_end or 1
  end
  table.sort(threads, function(a, b)
    if a.first ~= b.first then
      return a.first < b.first
    elseif a.on_file ~= b.on_file then
      return a.on_file
    end
    return (a.comments[1].timestamp or 0) < (b.comments[1].timestamp or 0)
  end)
  return threads
end

--- A thread as {text, highlight} lines.
local function thread_lines(thread, width)
  local lines = {}
  for index, comment in ipairs(thread.comments) do
    local indent = index > 1 and "  " or ""
    for _, text in ipairs(wrap(comment.comment, width - #indent)) do
      table.insert(lines, { indent .. text, "CommentaryMargin" })
    end
    local meta = (thread.on_file and index == 1 and "File · " or "") .. (comment.author or "Unknown")
    if comment.timestamp then
      meta = meta .. " · " .. os.date("%b %d %H:%M", comment.timestamp)
    end
    table.insert(lines, { indent .. meta, "CommentaryMarginMeta" })
  end
  return lines
end

--- Screen row of a line inside a window, 1-based; hidden lines count as the
--- visible text above them. Nil when the line is scrolled out of view.
local function window_row(win, line)
  local info = vim.fn.getwininfo(win)[1]
  if line > info.botline then
    return nil
  end
  for candidate = line, info.topline, -1 do
    local hidden = require("commentary.utils").is_line_hidden(win, candidate)
    local row = hidden and 0 or vim.fn.screenpos(win, candidate, 1).row
    if row > 0 then
      return row - info.winrow - info.winbar + 1
    end
  end
end

local function is_active(win, thread)
  local cursor = vim.api.nvim_win_get_cursor(win)[1]
  local utils = require("commentary.utils")
  return utils.last_line_at(win, cursor) >= thread.first and cursor <= thread.last
end

local function draw_margin(win, margin, threads)
  local height = vim.api.nvim_win_get_height(margin)
  local width = math.min(vim.api.nvim_win_get_width(margin) - frame, widest())
  local limit = options().max_lines or 0
  limit = limit > 0 and limit or math.huge
  local notes = {}
  for _, thread in ipairs(threads) do
    local row = window_row(win, thread.first)
    if row then
      table.insert(notes, { row = row, thread = thread, active = is_active(win, thread) })
    end
  end

  local rows, marks, free = {}, {}, 1
  for row = 1, height do
    rows[row] = ""
  end
  for index, note in ipairs(notes) do
    local start = math.max(note.row, free)
    local lines = thread_lines(note.thread, width)
    -- A thread is cut to the limit, and to the space above the next one. The
    -- one under the cursor is always complete.
    local following = notes[index + 1]
    local room = #lines
    if not note.active then
      room = math.min(room, limit, following and math.max(1, following.row - start - 1) or room)
    end
    if room < #lines then
      local more = #note.thread.comments > 1 and (" … +" .. #note.thread.comments - 1) or " …"
      local text = lines[room][1]
      while vim.fn.strdisplaywidth(text .. more) > width do
        -- Drop whole words where possible.
        local shorter = text:match("^(.*%S)%s+%S*$")
        text = shorter or vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
      end
      lines = vim.list_slice(lines, 1, room)
      lines[room] = { text .. more, lines[room][2] }
    end
    for offset, line in ipairs(lines) do
      local row = start + offset - 1
      if row <= height then
        rows[row] = "  ┃ " .. line[1]
        table.insert(marks, { row - 1, 2, 2 + #"┃", note.active and "CommentaryMarginActive" or "CommentaryMarginBar" })
        table.insert(marks, { row - 1, 3 + #"┃", #rows[row], line[2] })
      end
    end
    free = start + #lines + (room < #lines and 0 or 1)
  end

  local buf = vim.api.nvim_win_get_buf(margin)
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), rows) then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, rows)
  end
  vim.api.nvim_buf_clear_namespace(buf, ns_margin, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns_margin, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
end

local function draw_below(win, threads)
  local buf = vim.api.nvim_win_get_buf(win)
  local info = vim.fn.getwininfo(win)[1]
  local host = hosts[win]
  local indent, width = 0, info.width - info.textoff
  if host and host.indent then
    indent, width = host.indent()
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local by_line = {}
  for _, thread in ipairs(threads) do
    local line, label = thread.last, nil
    if host and host.below then
      line, label = host.below(line)
    end
    line = math.max(1, math.min(line, count))
    by_line[line] = by_line[line] or {}
    if label and label ~= "" then
      table.insert(by_line[line], { { (" "):rep(indent) }, { "┃ ", "CommentaryMarginBar" }, { label, "CommentaryMarginMeta" } })
    end
    for _, text in ipairs(thread_lines(thread, math.min(width - 3, 80))) do
      table.insert(by_line[line], { { (" "):rep(indent) }, { "┃ ", "CommentaryMarginBar" }, text })
    end
  end
  for line, lines in pairs(by_line) do
    -- At the end of the line, so they follow virtual lines other plugins put there.
    local column = #vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1]
    vim.api.nvim_buf_set_extmark(buf, ns_below, line - 1, column, { virt_lines = lines })
  end
end

local function close_float()
  if valid(float) then
    vim.api.nvim_win_close(float, true)
  end
  float = nil
end

local function draw_float(win, threads)
  local mode = vim.api.nvim_get_mode().mode
  if win ~= vim.api.nvim_get_current_win() or not mode:match("^n") then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local width = math.min(info.width - info.textoff - 4, 60)
  local lines, last = {}, nil
  for _, thread in ipairs(threads) do
    if is_active(win, thread) then
      vim.list_extend(lines, thread_lines(thread, width))
      last = math.max(last or 0, thread.last)
    end
  end
  if #lines == 0 or width < 10 then
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function(line) return line[1] end, lines))
  for index, line in ipairs(lines) do
    vim.api.nvim_buf_set_extmark(buf, ns_margin, index - 1, 0, { end_col = #line[1], hl_group = line[2] })
  end
  local cursor = vim.api.nvim_win_get_cursor(win)[1]
  float = vim.api.nvim_open_win(buf, false, {
    relative = "win",
    win = win,
    row = require("commentary.ui")._row_beside(win, cursor, last, #lines + 2),
    col = info.textoff,
    width = width,
    height = #lines,
    style = "minimal",
    border = "rounded",
    focusable = false,
    noautocmd = true,
  })
  require("commentary.ui")._set_float_colors(float)
end

local function close_margin(win)
  local margin = owned[win]
  owned[win], widths[win] = nil, nil
  if valid(margin) then
    pcall(vim.api.nvim_win_close, margin, true)
  end
end

local function open_margin(win, width)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local margin = vim.api.nvim_open_win(buf, false, {
    split = "right",
    win = win,
    width = width,
    style = "minimal",
    noautocmd = true,
  })
  vim.wo[margin].winfixwidth = true
  vim.wo[margin].wrap = false
  vim.wo[margin].winfixbuf = true
  owned[win], widths[win] = margin, width
  return margin
end

--- Move the border between a window and its margin; others keep their width.
local function resize_margin(win, margin, available, width)
  widths[win] = width
  vim.wo[margin].winfixwidth = false
  vim.api.nvim_win_set_width(win, available - width - 1)
  vim.wo[margin].winfixwidth = true
end

--- The margin window for a source window, or nil when it does not fit.
local function margin_for(win, count)
  local config = options()
  if hosts[win] then
    -- The host may have come after a margin was opened here, which takes its room.
    close_margin(win)
    return hosts[win].window(count, config.width)
  end
  local margin = valid(owned[win]) and owned[win] or nil
  local available = vim.api.nvim_win_get_width(win) + (margin and vim.api.nvim_win_get_width(margin) + 1 or 0)
  local width = count > 0 and width_for(available) or nil
  if not width then
    close_margin(win)
    return nil
  elseif not margin then
    return open_margin(win, width)
  elseif width ~= widths[win] then
    -- Only when the room changed, so a width set by hand stays until then.
    resize_margin(win, margin, available, width)
  end
  return margin
end

--- Where a buffer's comments are currently shown.
---@param bufnr integer
---@return string? mode "margin", "below", "eol", or "cursor"; nil when margins are disabled
function M.mode(bufnr)
  if not M.enabled() then
    return nil
  end
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    return "eol"
  end
  local margin = hosts[win] and hosts[win].window(#threads_of(snapshot[bufnr]), options().width) or owned[win]
  return valid(margin) and "margin" or options().narrow
end

local function draw()
  pending = false
  close_float()
  for win, margin in pairs(owned) do
    if not valid(win) then
      close_margin(win)
    elseif not valid(margin) then
      owned[win], widths[win] = nil, nil
    end
  end
  if not M.enabled() then
    for win in pairs(owned) do
      close_margin(win)
    end
    return
  end
  -- Lines may have moved since the last sync. Follow the text, and leave it to
  -- the sync to decide whether a comment lost its line.
  local anchor = require("commentary.anchor")
  for buf, comments in pairs(snapshot) do
    snapshot[buf] = anchor.current_positions(comments)
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns_below, 0, -1)
    end
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = valid(win) and vim.api.nvim_win_get_buf(win)
    if buf and vim.bo[buf].buftype == "" and vim.api.nvim_win_get_config(win).relative == "" then
      local threads = threads_of(snapshot[buf])
      local margin = margin_for(win, #threads)
      if margin then
        draw_margin(win, margin, threads)
      elseif win == vim.fn.bufwinid(buf) then
        if options().narrow == "below" then
          draw_below(win, threads)
        elseif options().narrow == "cursor" then
          draw_float(win, threads)
        end
      end
      local comment = require("commentary.comment")
      comment.update_virtual_text(buf, snapshot[buf] or {}, not margin and options().narrow == "eol", win)
      comment.update_signs(buf, snapshot[buf] or {}, win)
    end
  end
end

--- Redraw on the next event-loop turn. Repeated calls draw once.
---@param comments_by_buf table<integer, table[]>?
function M.refresh(comments_by_buf)
  if comments_by_buf then
    snapshot = comments_by_buf
  end
  if not pending then
    pending = true
    vim.schedule(draw)
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("CommentaryMargin", { clear = true })
  if not M.enabled() then
    M.refresh()
    return
  end
  vim.api.nvim_create_autocmd(
    {
      "WinScrolled",
      "WinResized",
      "VimResized",
      "CursorMoved",
      "TextChanged",
      "TextChangedI",
      "BufWinEnter",
      "WinClosed",
      "TabEnter",
    },
    { group = group, callback = function() M.refresh() end, desc = "Redraw margin comments" }
  )
  -- Without this, :q on the source window would leave its margin behind.
  vim.api.nvim_create_autocmd("QuitPre", {
    group = group,
    callback = function() close_margin(vim.api.nvim_get_current_win()) end,
    desc = "Close the margin together with its window",
  })
  M.refresh()
end

return M
