--- Comments shown beside the text, level with the lines they are about.
---
--- Each thread is a note: a small floating window over the right side of the
--- source window that cannot get the focus. Notes never cover code. When the
--- source window is too narrow for a margin, comments fall back to
--- `ui.margin.narrow`: "eol", "below", or "cursor".
local M = {}

local ns_margin = vim.api.nvim_create_namespace("CommentaryMargin")
local ns_below = vim.api.nvim_create_namespace("CommentaryMarginBelow")

---@class CommentaryMarginHost
---@field area fun(threads: integer, width: integer): integer?, integer? First column of the free space to the
--- right of the text (0-based, in the window) and its width, or nil when there is no room for `width` columns of text
---@field below (fun(line: integer): integer, string?)? Line to put a "below" comment under, and a label for it
---@field indent (fun(): integer, integer)? Text indent and text width for "below" comments

local hosts = {} ---@type table<integer, CommentaryMarginHost>
local notes = {} ---@type table<integer, { win: integer, buf: integer, config: table }[]> by source window
local snapshot = {} ---@type table<integer, table[]> buffer -> comments
local float, pending

local function options()
  return require("commentary.config").get("ui.margin") or {}
end

function M.enabled()
  return options().enabled == true
end

--- The bar of a note, with a blank on either side.
local frame = 3

--- The most columns the text of a comment may take.
local function widest()
  return math.max(options().width, options().max_width or 0)
end

--- Columns for the margin of a window. What is left after `text_width` columns for
--- the text is halved.
---@param available integer
---@return integer? width Nil when it does not fit
local function width_for(available)
  local config = options()
  local text = available - config.width - frame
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
    local meta = (thread.on_file and index == 1 and "File · " or "") .. require("commentary.utils").author_label(comment)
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

--- The rows of a window where code reaches a column, by row.
local function rows_reaching(win, col)
  local info = vim.fn.getwininfo(win)[1]
  local buf = vim.api.nvim_win_get_buf(win)
  local utils = require("commentary.utils")
  local height = info.height - info.winbar
  local taken = {}
  -- The line after the last complete one may show in part.
  local last = math.min(info.botline + 1, vim.api.nvim_buf_line_count(buf))
  vim.api.nvim_win_call(win, function()
    local leftcol = vim.fn.winsaveview().leftcol
    for line = info.topline, last do
      local text = vim.fn.getline(line)
      local width = vim.fn.strdisplaywidth(text)
      if info.textoff + width - leftcol > col and vim.fn.foldclosed(line) == -1 and not utils.is_line_hidden(win, line) then
        local function row_of(column)
          local row = vim.fn.screenpos(win, line, column).row
          return row > 0 and row - info.winrow - info.winbar + 1 or nil
        end
        if not vim.wo[win].wrap then
          taken[window_row(win, line) or 0] = true
        else
          local first, finish = row_of(1), row_of(math.max(1, #text))
          if first or finish then
            local position = vim.fn.screenpos(win, line, math.max(1, #text))
            for row = first or 1, finish and finish - 1 or height do
              taken[row] = true
            end
            if finish and position.endcol - info.wincol + 1 > col then
              taken[finish] = true
            end
          end
        end
      end
    end
  end)
  return taken
end

--- Cut lines to `room`, and mark that there is more.
local function shorten(lines, room, comments, width)
  local more = #comments > 1 and (" … +" .. #comments - 1) or " …"
  if vim.iter(comments):any(require("commentary.utils").is_staged) then
    more = more .. " (staged)"
  end
  local text = lines[room][1]
  while text ~= "" and vim.fn.strdisplaywidth(text .. more) > width do
    -- Drop whole words where possible.
    text = text:match("^(.*%S)%s+%S*$") or vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
  end
  local group = lines[room][2]
  lines = vim.list_slice(lines, 1, room)
  lines[room] = { text .. more, group }
  return lines
end

--- How far below its line a note may start to get past long lines.
local furthest = 3

--- Where the notes of a window go.
---@return { row: integer, lines: table[], active: boolean }[] placed Rows are 1-based
---@return table[] left_out Threads whose line is on the screen, but without room beside it
local function place(win, threads, col, width)
  local info = vim.fn.getwininfo(win)[1]
  local height = info.height - info.winbar
  local limit = options().max_lines or 0
  local taken = hosts[win] and {} or rows_reaching(win, col)
  local visible = {}
  for _, thread in ipairs(threads) do
    local row = window_row(win, thread.first)
    if row then
      table.insert(visible, { row = row, thread = thread })
    end
  end
  local placed, left_out, free = {}, {}, 1
  for index, note in ipairs(visible) do
    local start = math.max(note.row, free)
    local furthest_start = start + furthest
    while taken[start] and start < furthest_start do
      start = start + 1
    end
    if taken[start] or start > height then
      table.insert(left_out, note.thread)
    else
      local lines = thread_lines(note.thread, width)
      local following = visible[index + 1]
      local room = math.min(#lines, limit > 0 and limit or #lines, height - start + 1)
      if following then
        room = math.min(room, math.max(1, following.row - start - 1))
      end
      for row = start + 1, start + room - 1 do
        if taken[row] then
          room = row - start
          break
        end
      end
      local cut = room < #lines
      if cut then
        lines = shorten(lines, room, note.thread.comments, width)
      end
      table.insert(placed, { row = start, lines = lines, active = is_active(win, note.thread) })
      free = start + room + (cut and 0 or 1)
    end
  end
  return placed, left_out
end

local function close_notes(win, from)
  local list = notes[win] or {}
  for index = #list, from or 1, -1 do
    if valid(list[index].win) then
      pcall(vim.api.nvim_win_close, list[index].win, true)
    end
    list[index] = nil
  end
  if #list == 0 then
    notes[win] = nil
  end
end

--- Show a note in a floating window, or change the one that is there.
local function show_note(win, index, note, col)
  local text, width = {}, 1
  for row, line in ipairs(note.lines) do
    text[row] = "┃ " .. line[1]
    width = math.max(width, vim.fn.strdisplaywidth(text[row]))
  end
  local place_at = {
    relative = "win",
    win = win,
    row = note.row - 1,
    col = col,
    width = width,
    height = #text,
    focusable = false,
    zindex = 20, -- Below the windows of other plugins.
  }
  notes[win] = notes[win] or {}
  local shown = notes[win][index]
  if not shown or not valid(shown.win) then
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    shown = { buf = buf, config = place_at }
    shown.win = vim.api.nvim_open_win(buf, false, vim.tbl_extend("force", place_at, { style = "minimal", noautocmd = true }))
    vim.wo[shown.win].wrap = false
    vim.wo[shown.win].winhighlight = "NormalFloat:CommentaryMargin"
    notes[win][index] = shown
  elseif not vim.deep_equal(shown.config, place_at) then
    vim.api.nvim_win_set_config(shown.win, place_at)
    shown.config = place_at
  end
  local buf = shown.buf
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), text) then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
  end
  vim.api.nvim_buf_clear_namespace(buf, ns_margin, 0, -1)
  local bar = note.active and "CommentaryMarginActive" or "CommentaryMarginBar"
  for row, line in ipairs(note.lines) do
    vim.api.nvim_buf_set_extmark(buf, ns_margin, row - 1, 0, { end_col = #"┃", hl_group = bar })
    vim.api.nvim_buf_set_extmark(buf, ns_margin, row - 1, #"┃ ", { end_col = #text[row], hl_group = line[2] })
  end
end

--- Draw the threads of a window into its margin.
---@return table[] left_out
local function draw_margin(win, threads, col, width)
  local placed, left_out = place(win, threads, col, math.min(width - frame, widest()))
  for index, note in ipairs(placed) do
    show_note(win, index, note, col + 1)
  end
  close_notes(win, #placed + 1)
  return left_out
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

--- The free columns to the right of the text, or nil when there is no room.
---@return integer? col
---@return integer? width
local function margin_of(win, count)
  if count == 0 then
    return nil
  elseif hosts[win] then
    return hosts[win].area(count, options().width)
  end
  local available = vim.api.nvim_win_get_width(win)
  local width = width_for(available)
  if width then
    return available - width, width
  end
end

local function draw()
  pending = false
  close_float()
  for win in pairs(notes) do
    if not valid(win) or not M.enabled() then
      close_notes(win)
    end
  end
  for win in pairs(hosts) do
    if not valid(win) then
      hosts[win] = nil
    end
  end
  if not M.enabled() then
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
      local col, width = margin_of(win, #threads)
      local at_end = snapshot[buf] or {}
      if col then
        at_end = {}
        for _, thread in ipairs(draw_margin(win, threads, col, width)) do
          vim.list_extend(at_end, thread.comments)
        end
      else
        close_notes(win)
        if win == vim.fn.bufwinid(buf) then
          if options().narrow == "below" then
            draw_below(win, threads)
          elseif options().narrow == "cursor" then
            draw_float(win, threads)
          end
        end
      end
      local comment = require("commentary.comment")
      comment.update_virtual_text(buf, at_end, options().narrow == "eol", win)
      comment.update_signs(buf, snapshot[buf] or {}, win)
    elseif buf and notes[win] then
      close_notes(win)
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
  M.refresh()
end

return M
